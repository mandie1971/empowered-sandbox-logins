/**
 * Keeps an eye on production's login certificate (the one the Identity Provider signs with).
 * When it expires, every sandbox login stops working.
 *
 *   fetch()  - callouts only: reads which certificate the Identity Provider uses and when it expires
 *   save(i)  - saves that in the Sandbox Login Settings custom setting (so pages don't call out)
 *              and emails Empowered Sandbox Logins admins 30 and 7 days before it expires
 *   status() - what the Logins page shows (no callouts)
 *
 * Called by the nightly sync and the "Sync sandboxes" button. Never deletes anything.
 */
public without sharing class SandboxCertWatch {

    public static final String LEVEL_OK = 'OK';
    public static final String LEVEL_WARN = 'WARN';      // 60 days or less
    public static final String LEVEL_DANGER = 'DANGER';  // 14 days or less, or expired
    private static final List<Integer> REMINDER_DAYS = new List<Integer>{ 30, 7 };
    private static final String ADMIN_PERMISSION_SET = 'Sandbox_Logins_Admin';

    public class Info {
        public String name;
        public Datetime expires;
        public Datetime created;
    }

    /** What the page needs. */
    public class Status {
        @AuraEnabled public String name;
        @AuraEnabled public Datetime expires;
        @AuraEnabled public Integer daysLeft;
        @AuraEnabled public String level;
    }

    // ---------- Callouts ----------

    /** Which certificate the Identity Provider signs with. Null if the Identity Provider is off or it can't tell. */
    public static Info fetch() {
        String certBase64 = idpCertificate(get('/.well-known/samlidp.xml'));
        if (String.isBlank(certBase64)) {
            return null;
        }
        String certHex = EncodingUtil.convertToHex(EncodingUtil.base64Decode(certBase64));
        Map<String, Object> q = (Map<String, Object>) JSON.deserializeUntyped(get(
            '/services/data/v62.0/tooling/query?q=' + EncodingUtil.urlEncode(
                'SELECT DeveloperName, ExpirationDate, CreatedDate FROM Certificate', 'UTF-8')));
        // A Salesforce certificate carries its own name (CN=<name>), so find the one whose name is inside it.
        Info best;
        for (Object o : (List<Object>) q.get('records')) {
            Map<String, Object> row = (Map<String, Object>) o;
            String devName = (String) row.get('DeveloperName');
            if (String.isNotBlank(devName) && certHex.contains(EncodingUtil.convertToHex(Blob.valueOf(devName)))
                    && (best == null || devName.length() > best.name.length())) {
                best = new Info();
                best.name = devName;
                best.expires = toDatetime(row.get('ExpirationDate'));
                best.created = toDatetime(row.get('CreatedDate'));
            }
        }
        return best;
    }

    /**
     * When production got a Remote Site Setting for its own My Domain (null if none).
     * Sandboxes refreshed or created after that copy it, so their cards can skip that step.
     */
    public static Datetime fetchRemoteSiteCreated() {
        String domain = URL.getOrgDomainUrl().toExternalForm().removeEnd('/');
        Map<String, Object> q = (Map<String, Object>) JSON.deserializeUntyped(get(
            '/services/data/v62.0/tooling/query?q=' + EncodingUtil.urlEncode(
                'SELECT EndpointUrl, CreatedDate FROM RemoteSiteSetting', 'UTF-8')));
        Datetime earliest;
        for (Object o : (List<Object>) q.get('records')) {
            Map<String, Object> row = (Map<String, Object>) o;
            String url = ((String) row.get('EndpointUrl'));
            if (url != null && url.removeEnd('/').equalsIgnoreCase(domain)) {
                Datetime created = toDatetime(row.get('CreatedDate'));
                if (earliest == null || created < earliest) {
                    earliest = created;
                }
            }
        }
        return earliest;
    }

    public static void saveRemoteSiteCreated(Datetime created) {
        Sandbox_Login_Settings__c s = settings();
        if (s.Prod_Remote_Site_Created__c == created) {
            return;
        }
        s.Prod_Remote_Site_Created__c = created;
        upsert s;
    }

    public static Datetime remoteSiteCreated() {
        Sandbox_Login_Settings__c s = settings();
        return s == null ? null : s.Prod_Remote_Site_Created__c;
    }

    /** The first X509Certificate in SAML metadata. */
    @TestVisible
    private static String idpCertificate(String metadataXml) {
        if (String.isBlank(metadataXml)) {
            return null;
        }
        Matcher m = Pattern.compile('<ds:X509Certificate>\\s*([A-Za-z0-9+/=\\s]+?)\\s*</ds:X509Certificate>').matcher(metadataXml);
        return m.find() ? m.group(1).deleteWhitespace() : null;
    }

    // ---------- Saves ----------

    public static void save(Info info) {
        if (info == null) {
            return;
        }
        Sandbox_Login_Settings__c s = settings();
        s.IdP_Cert_Name__c = info.name;
        s.IdP_Cert_Expires__c = info.expires;
        s.IdP_Cert_Created__c = info.created;

        // Reminders: once per certificate at each threshold.
        Integer days = daysLeft(info.expires);
        String sent = String.isBlank(s.Cert_Reminders_Sent__c) || !s.Cert_Reminders_Sent__c.startsWith(info.name + ':')
            ? info.name + ':' : s.Cert_Reminders_Sent__c;
        for (Integer threshold : REMINDER_DAYS) {
            String tag = String.valueOf(threshold);
            if (days != null && days <= threshold && !new Set<String>(sent.substringAfter(':').split(',')).contains(tag)) {
                emailAdmins(info, days);
                sent += (sent.endsWith(':') ? '' : ',') + tag;
                break; // one email per run
            }
        }
        s.Cert_Reminders_Sent__c = sent.left(120);
        upsert s;
    }

    private static void emailAdmins(Info info, Integer days) {
        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        String expiryDate = info.expires.format('MMMM d, yyyy');
        for (PermissionSetAssignment a : [
            SELECT AssigneeId FROM PermissionSetAssignment
            WHERE PermissionSet.Name = :ADMIN_PERMISSION_SET AND Assignee.IsActive = true
        ]) {
            Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
            m.setTargetObjectId(a.AssigneeId);
            m.setSaveAsActivity(false);
            m.setSubject('Sandbox logins stop working on ' + expiryDate + ' (' + days + ' days)');
            m.setPlainTextBody('Production\'s login certificate "' + info.name + '" expires on ' + expiryDate + '.\n'
                + 'When it does, every sandbox login from the Empowered Sandbox Logins page stops working.\n\n'
                + 'To renew it, open the Empowered Sandbox Logins app > Setup Guide > "Renew the certificate before it expires".\n'
                + URL.getOrgDomainUrl().toExternalForm() + '/lightning/n/Sandbox_Login_Setup\n');
            emails.add(m);
        }
        if (!emails.isEmpty()) {
            try {
                Messaging.sendEmail(emails, false);
            } catch (Exception e) {
                System.debug(LoggingLevel.WARN, 'Certificate reminder email failed: ' + e.getMessage());
            }
        }
    }

    // ---------- For the page ----------

    public static Status status() {
        Sandbox_Login_Settings__c s = settings();
        if (s == null || s.IdP_Cert_Expires__c == null) {
            return null;
        }
        Status st = new Status();
        st.name = s.IdP_Cert_Name__c;
        st.expires = s.IdP_Cert_Expires__c;
        st.daysLeft = daysLeft(s.IdP_Cert_Expires__c);
        st.level = st.daysLeft <= 14 ? LEVEL_DANGER : (st.daysLeft <= 60 ? LEVEL_WARN : LEVEL_OK);
        return st;
    }

    /** When the current certificate was created (cards linked before this still have the old one). */
    public static Datetime certificateCreated() {
        Sandbox_Login_Settings__c s = settings();
        return s == null ? null : s.IdP_Cert_Created__c;
    }

    // ---------- Helpers ----------

    /** One shared copy per transaction, so two saves in the same sync update the same record. */
    private static Sandbox_Login_Settings__c cached;
    private static Sandbox_Login_Settings__c settings() {
        if (cached == null) {
            cached = Sandbox_Login_Settings__c.getOrgDefaults();
        }
        return cached;
    }

    @TestVisible
    private static Integer daysLeft(Datetime expires) {
        return expires == null ? null : Date.today().daysBetween(expires.dateGmt());
    }

    private static String get(String path) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + SandboxRefreshChecker.NAMED_CREDENTIAL + path);
        req.setMethod('GET');
        req.setTimeout(30000);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() >= 300) {
            throw new CalloutException('HTTP ' + res.getStatusCode() + ' from ' + path);
        }
        return res.getBody();
    }

    private static Datetime toDatetime(Object value) {
        if (value == null) {
            return null;
        }
        String s = String.valueOf(value).replace('+0000', 'Z');
        return (Datetime) JSON.deserialize('"' + s + '"', Datetime.class);
    }
}
