/**
 * Keeps the Sandbox Cards in step with production's real list of sandboxes:
 *  - creates a card for any sandbox that doesn't have one yet
 *    (name, Sandbox Name, Sandbox URL, type and description filled in)
 *  - copies each sandbox's latest finished refresh into Last_Refreshed__c
 *    (and who activated it into Refreshed_By__c). A card refreshed after its
 *    Last Linked date greys itself out.
 *  - flags cards whose sandbox is being refreshed right now.
 * It can also START a refresh (startRefresh), for the Refresh sandbox button.
 *
 * Where the data comes from: production's Tooling API objects SandboxInfo
 * (the list of sandboxes) and SandboxProcess (one row per create/refresh).
 * Apex reaches them through the Named Credential "Sandbox_Logins_Tooling".
 *
 * Runs three ways:
 *  - nightly:   scheduled from the Setup Guide page (SandboxRefreshSchedule)
 *  - on demand: the "Sync sandboxes" button on the Logins tab
 *  - by hand:   System.enqueueJob(new SandboxRefreshChecker());
 */
public with sharing class SandboxRefreshChecker implements Queueable, Database.AllowsCallouts {

    public static final String NAMED_CREDENTIAL = 'Sandbox_Logins_Tooling';
    public static final String JOB_NAME = 'Sandbox Logins - nightly refresh check';
    @TestVisible
    private static final String API_VERSION = 'v62.0';
    // NOTE: no WHERE on Status. Salesforce ignores Status filters on SandboxProcess
    // (it returns 0 rows), so we fetch everything and check Status in Apex.
    @TestVisible
    private static final String PROCESS_QUERY =
        'SELECT SandboxName, Status, StartDate, EndDate, ActivatedDate, ActivatedById, CopyProgress, SandboxOrganization ' +
        'FROM SandboxProcess ORDER BY StartDate DESC';
    @TestVisible
    private static final String INFO_QUERY =
        'SELECT Id, SandboxName, Description, LicenseType FROM SandboxInfo ORDER BY SandboxName';

    /** What a sync did, for the message on the page. */
    public class SyncResult {
        @AuraEnabled public Integer created = 0;
        @AuraEnabled public Integer updated = 0;
    }

    /** One sandbox from SandboxInfo. */
    @TestVisible
    private class SandboxRow {
        public String infoId;
        public String name;
        public String description;
        public String licenseType;
    }

    /** What SandboxProcess tells us about one sandbox. */
    @TestVisible
    private class RefreshFacts {
        public Datetime lastRefreshed;   // newest finished refresh
        public Id refreshedBy;           // who activated it (may be null)
        public String orgId;             // the sandbox's org ID after that refresh (it changes every refresh)
        public Boolean inProgress = false;
        public Boolean needsActivation = false; // copy finished but nobody activated it yet (refreshed in Setup)
        public Boolean gone = false;     // newest row is Deleted: the sandbox no longer exists
    }

    // ---------- Ways to run it ----------

    /** Schedule a sync every night at 2 AM (scheduling user's time zone). Returns the job Id. */
    public static String scheduleNightly() {
        return System.schedule(JOB_NAME, '0 0 2 * * ?', new SandboxRefreshSchedule());
    }

    /** The Queueable part: does the actual sync. */
    public void execute(QueueableContext context) {
        try {
            SyncResult result = sync();
            System.debug(LoggingLevel.INFO, 'Sandbox Logins: created ' + result.created
                + ', updated ' + result.updated + ' card(s).');
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Sandbox Logins sync failed: ' + e.getMessage());
        }
    }

    // ---------- Sync ----------

    /**
     * Ask production for its sandboxes and their refreshes, then create/update cards.
     * Both callouts happen before any save, because Salesforce doesn't allow a callout after a save.
     */
    public static SyncResult sync() {
        Map<String, RefreshFacts> facts = parseRefreshes(toolingGet(queryPath(PROCESS_QUERY)));
        Map<String, SandboxRow> sandboxes = parseSandboxes(toolingGet(queryPath(INFO_QUERY)));
        // Also check production's login certificate. A problem here never stops the sandbox sync.
        SandboxCertWatch.Info cert;
        Datetime remoteSite;
        Boolean remoteSiteChecked = false;
        try {
            cert = SandboxCertWatch.fetch();
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Certificate check skipped: ' + e.getMessage());
        }
        try {
            remoteSite = SandboxCertWatch.fetchRemoteSiteCreated();
            remoteSiteChecked = true;
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Remote Site check skipped: ' + e.getMessage());
        }
        SyncResult result = applyChanges(sandboxes, facts, URL.getOrgDomainUrl().getHost());
        try {
            if (remoteSiteChecked) {
                SandboxCertWatch.saveRemoteSiteCreated(remoteSite);
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Remote Site check not saved: ' + e.getMessage());
        }
        try {
            SandboxCertWatch.save(cert);
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Certificate check not saved: ' + e.getMessage());
        }
        // Keep the login apps out of the App Launcher (catches ones made by hand too). Last, after every callout.
        SandboxLoginAppHider.hideLoginApps();
        return result;
    }

    /**
     * SandboxProcess JSON -> sandbox name (lower case) -> facts.
     * Rows come newest first. "In progress" only counts if the NEWEST row for a
     * sandbox is still running; the refresh date is the newest Completed row.
     */
    @TestVisible
    private static Map<String, RefreshFacts> parseRefreshes(String json) {
        Map<String, RefreshFacts> byName = new Map<String, RefreshFacts>();
        for (Map<String, Object> row : records(json)) {
            String name = (String) row.get('SandboxName');
            if (String.isBlank(name)) {
                continue;
            }
            String key = name.toLowerCase();
            String status = (String) row.get('Status');
            Boolean isNewestRow = !byName.containsKey(key);
            RefreshFacts f = isNewestRow ? new RefreshFacts() : byName.get(key);
            byName.put(key, f);

            if (isNewestRow && isPendingActivation(status)) {
                f.needsActivation = true;
            } else if (isNewestRow && isRunning(status)) {
                f.inProgress = true;
            }
            // Salesforce keeps the definition of a deleted sandbox, so skip those.
            if (isNewestRow && status != null && status.toLowerCase().startsWith('delet')) {
                f.gone = true;
            }
            if (status != 'Completed') {
                continue;
            }
            // Prefer the moment the new copy went live; fall back to when copying finished.
            Datetime finished = toDatetime(row.get('ActivatedDate'));
            if (finished == null) {
                finished = toDatetime(row.get('EndDate'));
            }
            if (finished != null && (f.lastRefreshed == null || finished > f.lastRefreshed)) {
                f.lastRefreshed = finished;
                Object who = row.get('ActivatedById');
                f.refreshedBy = who == null ? null : Id.valueOf(String.valueOf(who));
                f.orgId = (String) row.get('SandboxOrganization');
            }
        }
        return byName;
    }

    /** Anything that isn't finished, deleted or discarded counts as running. */
    @TestVisible
    private static Boolean isRunning(String status) {
        if (String.isBlank(status)) {
            return false;
        }
        String s = status.toLowerCase();
        return s != 'completed' && !s.startsWith('delet') && !s.startsWith('discard') && !s.startsWith('stopped');
    }

    /**
     * The copy is done but waits for someone to click Activate in Setup.
     * Salesforce reports this as the Status "Pending Activation".
     */
    @TestVisible
    private static Boolean isPendingActivation(String status) {
        return String.isNotBlank(status) && status.equalsIgnoreCase('Pending Activation');
    }

    /** SandboxInfo JSON -> sandbox name (lower case) -> sandbox. */
    @TestVisible
    private static Map<String, SandboxRow> parseSandboxes(String json) {
        Map<String, SandboxRow> sandboxes = new Map<String, SandboxRow>();
        for (Map<String, Object> row : records(json)) {
            String name = (String) row.get('SandboxName');
            if (String.isBlank(name)) {
                continue;
            }
            SandboxRow sb = new SandboxRow();
            sb.infoId = (String) row.get('Id');
            sb.name = name;
            sb.description = (String) row.get('Description');
            sb.licenseType = (String) row.get('LicenseType');
            sandboxes.put(name.toLowerCase(), sb);
        }
        return sandboxes;
    }

    /**
     * Updates existing cards and creates cards for new sandboxes.
     * A card matches a sandbox by Sandbox Name, or by its title if Sandbox Name is blank.
     */
    @TestVisible
    private static SyncResult applyChanges(Map<String, SandboxRow> sandboxes,
                                           Map<String, RefreshFacts> facts, String prodHost) {
        SyncResult result = new SyncResult();
        Set<String> hasCard = new Set<String>();
        List<Sandbox_Card__c> toUpdate = new List<Sandbox_Card__c>();

        for (Sandbox_Card__c card : [
            SELECT Id, Name, Sandbox_Name__c, Last_Refreshed__c, Refreshed_By__c,
                   Refresh_In_Progress__c, Needs_Activation__c, Sandbox_Type__c, Sandbox_Info_Id__c, Active__c,
                   IdP_Login_URL__c
            FROM Sandbox_Card__c
            WITH USER_MODE
        ]) {
            String key = String.isNotBlank(card.Sandbox_Name__c)
                ? card.Sandbox_Name__c.toLowerCase()
                : card.Name.toLowerCase();
            if (!sandboxes.containsKey(key) && !facts.containsKey(key)) {
                continue;
            }
            hasCard.add(key);

            // Deleted sandbox: hide its card (never delete records).
            RefreshFacts gone = facts.get(key);
            if (gone != null && gone.gone) {
                if (card.Active__c) {
                    toUpdate.add(new Sandbox_Card__c(Id = card.Id, Active__c = false));
                }
                continue;
            }

            Sandbox_Card__c change = new Sandbox_Card__c(Id = card.Id);
            Boolean changed = false;
            SandboxRow sb = sandboxes.get(key);
            if (sb != null) {
                if (String.isBlank(card.Sandbox_Name__c)) {
                    change.Sandbox_Name__c = sb.name;
                    changed = true;
                }
                if (sb.licenseType != null && sb.licenseType != card.Sandbox_Type__c) {
                    change.Sandbox_Type__c = sb.licenseType;
                    changed = true;
                }
                if (sb.infoId != null && sb.infoId != card.Sandbox_Info_Id__c) {
                    change.Sandbox_Info_Id__c = sb.infoId;
                    changed = true;
                }
            }
            RefreshFacts f = facts.get(key);
            Boolean running = f != null && f.inProgress;
            if (running != card.Refresh_In_Progress__c) {
                change.Refresh_In_Progress__c = running;
                changed = true;
            }
            Boolean waiting = f != null && f.needsActivation;
            if (waiting != card.Needs_Activation__c) {
                change.Needs_Activation__c = waiting;
                changed = true;
            }
            if (f != null && f.lastRefreshed != null
                    && (card.Last_Refreshed__c == null || f.lastRefreshed > card.Last_Refreshed__c)) {
                change.Last_Refreshed__c = f.lastRefreshed;
                change.Refreshed_By__c = f.refreshedBy;
                changed = true;
            }
            // A refresh gives the sandbox a new org ID, which is part of its Login URL (?so=...).
            String newUrl = f == null ? null : loginUrlForOrg(card.IdP_Login_URL__c, f.orgId);
            if (newUrl != null) {
                change.IdP_Login_URL__c = newUrl;
                changed = true;
            }
            if (changed) {
                toUpdate.add(change);
            }
        }

        List<Sandbox_Card__c> toCreate = new List<Sandbox_Card__c>();
        for (String key : sandboxes.keySet()) {
            if (hasCard.contains(key)) {
                continue;
            }
            SandboxRow sb = sandboxes.get(key);
            RefreshFacts f = facts.get(key);
            if (f != null && f.gone) {
                continue; // deleted sandbox: no card
            }
            toCreate.add(new Sandbox_Card__c(
                Name = sb.name,
                Sandbox_Name__c = sb.name,
                Sandbox_URL__c = sandboxUrl(prodHost, sb.name),
                Sandbox_Type__c = sb.licenseType,
                Sandbox_Info_Id__c = sb.infoId,
                Description__c = sb.description == null ? null : sb.description.left(255),
                Last_Refreshed__c = f == null ? null : f.lastRefreshed,
                Refreshed_By__c = f == null ? null : f.refreshedBy,
                Refresh_In_Progress__c = f != null && f.inProgress,
                Needs_Activation__c = f != null && f.needsActivation,
                Active__c = true
            ));
        }

        if (!toUpdate.isEmpty()) {
            Database.update(toUpdate, AccessLevel.USER_MODE);
        }
        if (!toCreate.isEmpty()) {
            Database.insert(toCreate, AccessLevel.USER_MODE);
        }
        result.updated = toUpdate.size();
        result.created = toCreate.size();
        return result;
    }

    // ---------- Start a refresh ----------

    /**
     * Starts a refresh of the card's sandbox. The caller must type the sandbox
     * name to confirm, because a refresh wipes the sandbox.
     * Salesforce starts a refresh when SandboxInfo is updated with its LicenseType.
     * AutoActivate makes the new copy go live as soon as it's ready (no trip to Setup).
     */
    public static void startRefresh(Id cardId, String typedName) {
        Sandbox_Card__c card = [
            SELECT Id, Sandbox_Name__c, Sandbox_Type__c, Sandbox_Info_Id__c
            FROM Sandbox_Card__c WHERE Id = :cardId WITH USER_MODE
        ];
        if (String.isBlank(card.Sandbox_Name__c) || String.isBlank(typedName)
                || !card.Sandbox_Name__c.equalsIgnoreCase(typedName.trim())) {
            throw new RefreshCheckException('The name you typed doesn\'t match this sandbox. Nothing was refreshed.');
        }
        if (String.isBlank(card.Sandbox_Info_Id__c) || String.isBlank(card.Sandbox_Type__c)) {
            throw new RefreshCheckException('Click Sync sandboxes first, so the card knows which sandbox to refresh.');
        }

        Map<String, Object> body = new Map<String, Object>{
            'LicenseType' => card.Sandbox_Type__c,
            'AutoActivate' => true
        };
        // A Partial Copy refresh needs its sandbox template (a Full one may have one too), and
        // Salesforce won't reuse it on its own. Read it (and any post-copy Apex class) and send them back.
        if (card.Sandbox_Type__c == 'PARTIAL' || card.Sandbox_Type__c == 'FULL') {
            Map<String, Object> info = (Map<String, Object>) JSON.deserializeUntyped(toolingGet(
                '/services/data/' + API_VERSION + '/tooling/sobjects/SandboxInfo/' + card.Sandbox_Info_Id__c));
            String templateId = (String) info.get('TemplateId');
            if (String.isBlank(templateId) && card.Sandbox_Type__c == 'PARTIAL') {
                throw new RefreshCheckException('This Partial Copy sandbox has no sandbox template, so it can\'t be '
                    + 'refreshed from here. Refresh it from Setup > Sandboxes and pick a template.');
            }
            if (String.isNotBlank(templateId)) {
                body.put('TemplateId', templateId);
            }
            String apexClassId = (String) info.get('ApexClassId');
            if (String.isNotBlank(apexClassId)) {
                body.put('ApexClassId', apexClassId);
            }
        }

        HttpRequest req = new HttpRequest();
        // Apex can't send PATCH directly; Salesforce accepts POST + _HttpMethod=PATCH.
        req.setEndpoint('callout:' + NAMED_CREDENTIAL + '/services/data/' + API_VERSION
            + '/tooling/sobjects/SandboxInfo/' + card.Sandbox_Info_Id__c + '?_HttpMethod=PATCH');
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setBody(System.JSON.serialize(body));
        req.setTimeout(60000);

        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 204 && res.getStatusCode() != 200) {
            throw new RefreshCheckException('Salesforce didn\'t start the refresh (' + res.getStatusCode()
                + '): ' + readSalesforceError(res.getBody()));
        }
        Database.update(new Sandbox_Card__c(Id = card.Id,
            Refresh_In_Progress__c = true, Needs_Activation__c = false), AccessLevel.USER_MODE);
    }

    // ---------- Helpers ----------

    private static String queryPath(String soql) {
        return '/services/data/' + API_VERSION + '/tooling/query?q=' + EncodingUtil.urlEncode(soql, 'UTF-8');
    }

    /** GET through the Named Credential and return the JSON. */
    private static String toolingGet(String path) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + NAMED_CREDENTIAL + path);
        req.setMethod('GET');
        req.setTimeout(60000);

        HttpResponse res = new Http().send(req);
        // Sandboxes can't see SandboxInfo/SandboxProcess (only production can).
        // The connection worked, so treat it as "no sandboxes" instead of an error.
        if (res.getStatusCode() == 404 && isSandbox()) {
            return '{"size":0,"done":true,"records":[]}';
        }
        if (res.getStatusCode() != 200) {
            throw new RefreshCheckException('Salesforce returned ' + res.getStatusCode()
                + ' when asking about sandboxes: ' + readSalesforceError(res.getBody()));
        }
        return res.getBody();
    }

    /** Pulls "message" out of a Salesforce error reply, or returns the start of the body. */
    @TestVisible
    private static String readSalesforceError(String body) {
        try {
            List<Object> errors = (List<Object>) System.JSON.deserializeUntyped(body);
            return (String) ((Map<String, Object>) errors[0]).get('message');
        } catch (Exception notThatShape) {
            return body == null ? '' : body.left(500);
        }
    }

    /**
     * Builds a sandbox's My Domain URL from production's.
     * acme.my.salesforce.com + uat -> https://acme--uat.sandbox.my.salesforce.com
     * Returns null when it can't tell (e.g. running inside a sandbox).
     */
    /**
     * If loginUrl is a sandbox SSO Login URL (…?so=<org ID>) for a different org ID,
     * returns the same URL with the new org ID. Otherwise null (nothing to change).
     * Cards with no URL, or a URL without ?so= (e.g. a production /idp/login link), are left alone.
     */
    @TestVisible
    private static String loginUrlForOrg(String loginUrl, String orgId) {
        if (String.isBlank(loginUrl) || String.isBlank(orgId)) {
            return null;
        }
        Matcher m = Pattern.compile('^(.*?)/?([?&])so=([A-Za-z0-9]{15,18})(.*)$').matcher(loginUrl.trim());
        if (!m.matches()) {
            return null;
        }
        String oldId = m.group(3);
        // equals(), not ==, because == ignores upper/lower case and org IDs are case-sensitive.
        if (oldId.left(15).equals(orgId.left(15))) {
            return null; // same org: nothing to do
        }
        return m.group(1) + m.group(2) + 'so=' + orgId.left(15) + m.group(4);
    }

    @TestVisible
    private static String sandboxUrl(String prodHost, String sandboxName) {
        if (String.isBlank(prodHost) || String.isBlank(sandboxName)
                || !prodHost.endsWith('.my.salesforce.com') || prodHost.contains('.sandbox.')) {
            return null;
        }
        return 'https://' + prodHost.removeEnd('.my.salesforce.com') + '--'
            + sandboxName.toLowerCase() + '.sandbox.my.salesforce.com';
    }

    @TestVisible
    private static Boolean isSandbox() {
        return [SELECT IsSandbox FROM Organization LIMIT 1].IsSandbox;
    }

    /** Pulls the "records" list out of a Tooling API reply. */
    private static List<Map<String, Object>> records(String json) {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        Map<String, Object> body = (Map<String, Object>) System.JSON.deserializeUntyped(json);
        List<Object> recs = (List<Object>) body.get('records');
        if (recs != null) {
            for (Object o : recs) {
                rows.add((Map<String, Object>) o);
            }
        }
        return rows;
    }

    /** The Tooling API sends dates like 2026-11-20T15:04:05.000+0000. */
    private static Datetime toDatetime(Object value) {
        if (value == null) {
            return null;
        }
        String s = String.valueOf(value).replace('+0000', 'Z');
        return (Datetime) System.JSON.deserialize('"' + s + '"', Datetime.class);
    }

    public class RefreshCheckException extends Exception {}
}
