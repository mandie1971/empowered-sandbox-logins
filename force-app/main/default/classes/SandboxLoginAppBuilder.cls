/**
 * "Step 1: Create a Login App" on a Sandbox Card.
 *
 * Creates the production side of single sign-on for one sandbox: a SAML External Client App
 * (Salesforce no longer allows new connected apps). It deploys the app's metadata through the
 * Metadata REST API, using the same Named Credential as the sandbox sync (Sandbox_Logins_Tooling).
 *
 *   start(card)  -> sends the deploy and returns its ID (it runs in the background, 1-2 minutes).
 *                   If the app already exists (e.g. the page was refreshed mid-build), returns '' instead.
 *   finish(card, deployId) -> when the deploy is done (or right away if deployId is blank): approves the
 *                             app's permission sets and puts its IdP-initiated login link on the card.
 *                             That link is <this org>/idp/login?app=<ID of the app's SAML settings record>.
 *
 * Running it again for the same sandbox just updates the same app. It never deletes anything.
 */
public with sharing class SandboxLoginAppBuilder {

    @TestVisible
    // v63.0+ is needed for the External Client App SAML settings record (ExtlClntAppSamlPlcyCnfg).
    private static final String API = '/services/data/v64.0';
    private static final String BOUNDARY = '----SandboxLoginsBoundary7MA4YWxk';
    private static final List<String> PERMISSION_SETS = new List<String>{ 'Sandbox_Logins_Admin', 'Sandbox_Logins_User' };
    // Production needs a test run for every deploy. This one is part of the app and is quick.
    private static final String TEST_CLASS = 'SandboxCardSharingTest';
    // Tests run in sandboxes; this lets them act as if they were in production.
    @TestVisible
    private static String orgHostOverride;

    /** What finish() tells the page. */
    public class Result {
        @AuraEnabled public Boolean done = false;
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String message;
        @AuraEnabled public String loginUrl;
        /** True while the permission sets are being given access in the background (the page keeps checking). */
        @AuraEnabled public Boolean granting = false;
        /** Where to do the access step by hand if the background job can't. */
        @AuraEnabled public String manualAccessSteps;
    }

    // ---------- Step A: send the deploy ----------

    public static String start(Sandbox_Card__c card) {
        String sandboxUrl = checkedSandboxUrl(card.Sandbox_URL__c);
        String name = appName(String.isNotBlank(card.Sandbox_Name__c) ? card.Sandbox_Name__c : card.Name);
        if (samlSettingsId(name) != null) {
            return ''; // already built: the page goes straight to finish()
        }
        String label = 'Sandbox Login - ' + (String.isNotBlank(card.Sandbox_Name__c) ? card.Sandbox_Name__c : card.Name);

        Blob zip = buildZip(name, label.left(80), sandboxUrl, orgDomain());
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + SandboxRefreshChecker.NAMED_CREDENTIAL + API + '/metadata/deployRequest');
        req.setMethod('POST');
        req.setTimeout(120000);
        req.setHeader('Content-Type', 'multipart/form-data; boundary=' + BOUNDARY);
        req.setBodyAsBlob(multipart(deployOptionsJson(), zip));
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() >= 300) {
            throw new AppException('Salesforce refused to create the login app: ' + errorText(res.getBody()));
        }
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        return (String) body.get('id');
    }

    // ---------- Step B: when the deploy is done, finish the setup ----------

    public static Result finish(Sandbox_Card__c card, String deployId) {
        Result r = new Result();
        if (String.isNotBlank(deployId)) {
            if (!Pattern.matches('[A-Za-z0-9]{15,18}', deployId)) {
                throw new AppException('That deploy ID isn\'t valid. Click "Step 1: Create a Login App" again.');
            }
            Map<String, Object> status = getJson(API + '/metadata/deployRequest/' + deployId + '?includeDetails=true');
            Map<String, Object> dr = (Map<String, Object>) status.get('deployResult');
            if (dr == null || dr.get('done') != true) {
                r.message = 'Still creating the login app…';
                return r;
            }
            if ((String) dr.get('status') != 'Succeeded') {
                r.done = true;
                r.message = 'Salesforce couldn\'t create the login app: ' + deployProblems(dr);
                return r;
            }
        }
        r.done = true;

        String name = appName(String.isNotBlank(card.Sandbox_Name__c) ? card.Sandbox_Name__c : card.Name);
        String samlId = samlSettingsId(name);
        if (samlId == null) {
            r.message = 'The login app "' + name + '" isn\'t there yet. Wait a minute and click "Step 1: Create a Login App" again.';
            return r;
        }
        String loginUrl = orgDomain() + '/idp/login?app=' + samlId.left(15);
        Id appId;
        for (ExternalClientApplication eca : [SELECT Id FROM ExternalClientApplication WHERE DeveloperName = :name LIMIT 1]) {
            appId = eca.Id;
        }

        r.loginUrl = loginUrl;
        r.manualAccessSteps = 'Give the Empowered Sandbox Logins Admin and User permission sets access to "' + name
            + '" (Setup > Permission Sets > open each one > External Client App Access > Edit).';

        // Callouts are done; now the save. Only the card here: Salesforce won't change a card and
        // permission-set access in the same step, so access is granted by a separate background job.
        if (card.IdP_Login_URL__c != loginUrl) {
            Database.update(new Sandbox_Card__c(Id = card.Id, IdP_Login_URL__c = loginUrl), AccessLevel.USER_MODE);
        }
        if (appId != null && !isApproved(appId)) {
            System.enqueueJob(new GrantAccess(appId));
            r.done = false;
            r.granting = true;
            r.message = 'Login app linked. Giving the permission sets access…';
            return r;
        }
        r.success = appId != null;
        r.message = r.success
            ? 'Login app linked and the permission sets have access. Next: set up the sandbox side (Next steps), then click Log in to test.'
            : 'Login app linked to this card. ' + r.manualAccessSteps;
        return r;
    }

    // ---------- Pieces ----------

    /** ID of the app's SAML settings record (it's the app= value in the IdP-initiated login link), or null. */
    @TestVisible
    private static String samlSettingsId(String name) {
        return toolingId('SELECT Id FROM ExtlClntAppSamlPlcyCnfg WHERE DeveloperName = \'' + name + '_samlPlcy\'');
    }

    private static String toolingId(String soql) {
        Map<String, Object> q = getJson(API + '/tooling/query?q=' + EncodingUtil.urlEncode(soql, 'UTF-8'));
        List<Object> rows = (List<Object>) q.get('records');
        return rows == null || rows.isEmpty() ? null : (String) ((Map<String, Object>) rows[0]).get('Id');
    }

    /** Only this org's own sandboxes: https://<this org>--<name>.sandbox.my.salesforce.com */
    @TestVisible
    private static String checkedSandboxUrl(String rawUrl) {
        String host = orgHostOverride != null ? orgHostOverride : URL.getOrgDomainUrl().getHost();
        String prefix = host.removeEnd('.my.salesforce.com');
        String clean = String.isBlank(rawUrl) ? '' : rawUrl.trim().removeEnd('/').toLowerCase();
        String expected = '^https://' + prefix.toLowerCase().replace('.', '\\.') + '--[a-z0-9]+\\.sandbox\\.my\\.salesforce\\.com$';
        if (host.contains('.sandbox.') || !Pattern.matches(expected, clean)) {
            throw new AppException('This card\'s Sandbox URL must look like https://' + prefix
                + '--<sandbox>.sandbox.my.salesforce.com (it\'s "' + rawUrl + '"). Fix it on the card, then try again.');
        }
        return clean;
    }

    /** Sandbox_Login_<name>: letters, digits and single underscores only. */
    public static String appName(String sandboxName) {
        String n = (sandboxName == null ? '' : sandboxName).replaceAll('[^A-Za-z0-9]', '_').replaceAll('_+', '_').removeEnd('_');
        return ('Sandbox_Login_' + n).left(40).removeEnd('_');
    }

    private static String orgDomain() {
        return URL.getOrgDomainUrl().toExternalForm().removeEnd('/');
    }

    @TestVisible
    private static Blob buildZip(String name, String label, String sandboxUrl, String issuer) {
        String ns = 'xmlns="http://soap.sforce.com/2006/04/metadata"';
        String xmlHead = '<?xml version="1.0" encoding="UTF-8"?>\n';
        String eca = xmlHead + '<ExternalClientApplication ' + ns + '>\n'
            + '    <contactEmail>' + esc(UserInfo.getUserEmail()) + '</contactEmail>\n'
            + '    <description>SAML single sign-on from production into ' + esc(sandboxUrl) + '. Created by Empowered Sandbox Logins.</description>\n'
            + '    <distributionState>Local</distributionState>\n'
            + '    <isProtected>false</isProtected>\n'
            + '    <label>' + esc(label) + '</label>\n'
            + '</ExternalClientApplication>\n';
        String plcy = xmlHead + '<ExtlClntAppConfigurablePolicies ' + ns + '>\n'
            + '    <externalClientApplication>' + name + '</externalClientApplication>\n'
            + '    <isEnabled>true</isEnabled>\n'
            + '    <isSamlPluginEnabled>true</isSamlPluginEnabled>\n'
            + '    <label>' + name + '_plcy</label>\n'
            + '</ExtlClntAppConfigurablePolicies>\n';
        String saml = xmlHead + '<ExtlClntAppSamlConfigurablePolicies ' + ns + '>\n'
            + '    <acsUrl>' + esc(sandboxUrl) + '</acsUrl>\n'
            + '    <encryptionType>AES_128</encryptionType>\n'
            + '    <entityUrl>' + esc(sandboxUrl) + '</entityUrl>\n'
            + '    <externalClientApplication>' + name + '</externalClientApplication>\n'
            + '    <issuer>' + esc(issuer) + '</issuer>\n'
            + '    <label>' + name + '_samlPlcy</label>\n'
            + '    <nameIdFormat>Unspecified</nameIdFormat>\n'
            + '    <signingAlgorithmType>SHA256</signingAlgorithmType>\n'
            + '    <subjectType>UserId</subjectType>\n'
            + '</ExtlClntAppSamlConfigurablePolicies>\n';
        String pkg = xmlHead + '<Package ' + ns + '>\n'
            + '    <types><members>' + name + '</members><name>ExternalClientApplication</name></types>\n'
            + '    <types><members>' + name + '_plcy</members><name>ExtlClntAppConfigurablePolicies</name></types>\n'
            + '    <types><members>' + name + '_samlPlcy</members><name>ExtlClntAppSamlConfigurablePolicies</name></types>\n'
            + '    <version>64.0</version>\n'
            + '</Package>\n';

        Compression.ZipWriter writer = new Compression.ZipWriter();
        writer.addEntry('package.xml', Blob.valueOf(pkg));
        writer.addEntry('externalClientApps/' + name + '.eca', Blob.valueOf(eca));
        writer.addEntry('extlClntAppPolicies/' + name + '_plcy.ecaPlcy', Blob.valueOf(plcy));
        writer.addEntry('extlClntAppSamlConfigurablePolicies/' + name + '_samlPlcy.ecaSamlPlcy', Blob.valueOf(saml));
        return writer.getArchive();
    }

    @TestVisible
    private static String deployOptionsJson() {
        return JSON.serialize(new Map<String, Object>{
            'deployOptions' => new Map<String, Object>{
                'checkOnly' => false,
                'singlePackage' => true,
                'rollbackOnError' => true,
                'testLevel' => 'RunSpecifiedTests',
                'runTests' => new List<String>{ TEST_CLASS }
            }
        });
    }

    /** multipart/form-data with a JSON part and a binary zip part. Joined as hex so the zip bytes stay intact. */
    @TestVisible
    private static Blob multipart(String json, Blob zip) {
        String head = '--' + BOUNDARY + '\r\n'
            + 'Content-Disposition: form-data; name="json"\r\nContent-Type: application/json\r\n\r\n'
            + json + '\r\n'
            + '--' + BOUNDARY + '\r\n'
            + 'Content-Disposition: form-data; name="file"; filename="deploy.zip"\r\nContent-Type: application/zip\r\n\r\n';
        String tail = '\r\n--' + BOUNDARY + '--\r\n';
        return EncodingUtil.convertFromHex(
            EncodingUtil.convertToHex(Blob.valueOf(head))
            + EncodingUtil.convertToHex(zip)
            + EncodingUtil.convertToHex(Blob.valueOf(tail)));
    }

    /** True if both permission sets already have access to the app. */
    @TestVisible
    private static Boolean isApproved(Id appId) {
        Set<Id> have = new Set<Id>();
        for (SetupEntityAccess sea : [SELECT ParentId FROM SetupEntityAccess WHERE SetupEntityId = :appId]) {
            have.add(sea.ParentId);
        }
        List<PermissionSet> sets = [SELECT Id FROM PermissionSet WHERE Name IN :PERMISSION_SETS];
        for (PermissionSet ps : sets) {
            if (!have.contains(ps.Id)) {
                return false;
            }
        }
        return !sets.isEmpty();
    }

    /** Gives the permission sets access in its own transaction (setup records can't share one with the card). */
    public class GrantAccess implements Queueable {
        private Id appId;
        public GrantAccess(Id appId) {
            this.appId = appId;
        }
        public void execute(QueueableContext ctx) {
            approvePermissionSets(appId);
            // Then hide the new app from the App Launcher (a separate job: setup changes don't mix well).
            if (!Test.isRunningTest()) {
                System.enqueueJob(new SandboxLoginAppHider.Job());
            }
        }
    }

    /**
     * Adds the permission sets' access to the app (skips ones already there).
     * Soft-fails (returns false) if Salesforce won't take it, so the card can explain the manual step.
     */
    @TestVisible
    private static Boolean approvePermissionSets(Id appId) {
        try {
            Set<Id> already = new Set<Id>();
            for (SetupEntityAccess sea : [SELECT ParentId FROM SetupEntityAccess WHERE SetupEntityId = :appId]) {
                already.add(sea.ParentId);
            }
            List<SetupEntityAccess> toAdd = new List<SetupEntityAccess>();
            for (PermissionSet ps : [SELECT Id FROM PermissionSet WHERE Name IN :PERMISSION_SETS]) {
                if (!already.contains(ps.Id)) {
                    toAdd.add(new SetupEntityAccess(ParentId = ps.Id, SetupEntityId = appId));
                }
            }
            if (!toAdd.isEmpty()) {
                insert toAdd;
            }
            return true;
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Could not approve permission sets: ' + e.getMessage());
            return false;
        }
    }

    private static Map<String, Object> getJson(String path) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + SandboxRefreshChecker.NAMED_CREDENTIAL + path);
        req.setMethod('GET');
        req.setTimeout(60000);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() >= 300) {
            throw new AppException('Salesforce returned an error: ' + errorText(res.getBody()));
        }
        return (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    }

    @TestVisible
    private static String deployProblems(Map<String, Object> dr) {
        List<String> problems = new List<String>();
        if (dr.get('errorMessage') != null) {
            problems.add((String) dr.get('errorMessage'));
        }
        Map<String, Object> details = (Map<String, Object>) dr.get('details');
        if (details != null && details.get('componentFailures') instanceof List<Object>) {
            for (Object o : (List<Object>) details.get('componentFailures')) {
                Map<String, Object> f = (Map<String, Object>) o;
                problems.add(f.get('fullName') + ': ' + f.get('problem'));
            }
        }
        return problems.isEmpty() ? 'unknown error' : String.join(problems, '; ');
    }

    @TestVisible
    private static String errorText(String body) {
        try {
            Object parsed = JSON.deserializeUntyped(body);
            if (parsed instanceof List<Object> && !((List<Object>) parsed).isEmpty()) {
                return (String) ((Map<String, Object>) ((List<Object>) parsed)[0]).get('message');
            }
        } catch (Exception notJson) {
            System.debug(LoggingLevel.FINE, 'Error body was not JSON');
        }
        return String.isBlank(body) ? 'no details' : body.left(300);
    }

    private static String esc(String s) {
        return s == null ? '' : s.escapeXml();
    }

    public class AppException extends Exception {}
}
