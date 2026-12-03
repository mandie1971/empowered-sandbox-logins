/**
 * Backs the Setup Guide page. Does the one-time setup for the nightly sync
 * so admins don't have to click through Named Credentials by hand:
 *   1. External Credential "Sandbox_Logins_Tooling" (OAuth client credentials)
 *   2. its "Default" principal, holding the app's Consumer Key + Secret
 *   3. Named Credential "Sandbox_Logins_Tooling" pointing at this org
 *   4. access to that principal for the Sandbox Logins - Admin permission set
 *   5. the nightly job
 * Each step is skipped if it already exists, so running it twice is safe.
 */
public with sharing class SandboxLoginSetup {

    public static final String CREDENTIAL = SandboxRefreshChecker.NAMED_CREDENTIAL;
    public static final String PRINCIPAL = 'Default';
    public static final String ADMIN_PERMISSION_SET = 'Sandbox_Logins_Admin';
    public static final String USER_PERMISSION_SET = 'Sandbox_Logins_User';

    /** What the checklist on the Setup Guide page shows. */
    public class Status {
        @AuraEnabled public Boolean externalCredentialReady = false;
        @AuraEnabled public Boolean namedCredentialReady = false;
        @AuraEnabled public Boolean accessReady = false;
        @AuraEnabled public Boolean nightlyReady = false;
        @AuraEnabled public Datetime nextRun;
        @AuraEnabled public String orgDomain;
        @AuraEnabled public String tokenUrl;
        @AuraEnabled public Boolean allReady = false;
        // The rest of the setup list on the Setup Guide page
        @AuraEnabled public Boolean adminAssigned = false;
        @AuraEnabled public Boolean userAssigned = false;
        @AuraEnabled public Boolean certChecked = false;   // the sync has read production's login certificate
        @AuraEnabled public Boolean certReady = false;     // Identity Provider on, certificate not expired
        @AuraEnabled public Datetime certExpires;
    }

    // ---------- Read: where are we? ----------

    @AuraEnabled
    public static Status getStatus() {
        Status s = new Status();
        s.orgDomain = URL.getOrgDomainUrl().toExternalForm();
        s.tokenUrl = s.orgDomain + '/services/oauth2/token';
        s.externalCredentialReady = !principalIds().isEmpty();
        s.namedCredentialReady = ![
            SELECT Id FROM NamedCredential WHERE DeveloperName = :CREDENTIAL LIMIT 1
        ].isEmpty();
        s.accessReady = hasAccess();
        CronTrigger job = nightlyJob();
        s.nightlyReady = job != null;
        s.nextRun = job == null ? null : job.NextFireTime;
        s.allReady = s.externalCredentialReady && s.namedCredentialReady && s.accessReady && s.nightlyReady;
        s.adminAssigned = isAssigned(ADMIN_PERMISSION_SET);
        s.userAssigned = isAssigned(USER_PERMISSION_SET);
        SandboxCertWatch.Status cert = SandboxCertWatch.status();
        s.certChecked = cert != null;
        s.certReady = cert != null && cert.daysLeft != null && cert.daysLeft >= 0;
        s.certExpires = cert == null ? null : cert.expires;
        return s;
    }

    // ---------- Write: the Connect button ----------

    /**
     * Creates whatever is missing and saves the key and secret.
     * The page then calls SandboxLoginController.syncSandboxes() and turnOnNightly()
     * separately, because Salesforce won't make a callout after setup changes
     * in the same transaction.
     */
    @AuraEnabled
    public static Status connect(String clientId, String clientSecret) {
        if (String.isBlank(clientId) || String.isBlank(clientSecret)) {
            throw auraError('Paste both the Consumer Key and the Consumer Secret.');
        }
        try {
            String tokenUrl = URL.getOrgDomainUrl().toExternalForm() + '/services/oauth2/token';
            if (principalIds().isEmpty()) {
                createExternalCredential(tokenUrl);
            }
            saveKeyAndSecret(clientId.trim(), clientSecret.trim());
            if ([SELECT Id FROM NamedCredential WHERE DeveloperName = :CREDENTIAL LIMIT 1].isEmpty()) {
                createNamedCredential(URL.getOrgDomainUrl().toExternalForm());
            }
            grantAccess();
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            throw auraError('Setup stopped: ' + e.getMessage());
        }
        return getStatus();
    }

    /** Schedules the nightly sync unless it's already scheduled. */
    @AuraEnabled
    public static Status turnOnNightly() {
        // A deploy of the Admin permission set wipes the principal access, so put it back if needed.
        grantAccess();
        if (nightlyJob() == null) {
            SandboxRefreshChecker.scheduleNightly();
        }
        return getStatus();
    }

    // ---------- The individual steps ----------

    @TestVisible
    private static void createExternalCredential(String tokenUrl) {
        ConnectApi.ExternalCredentialInput input = new ConnectApi.ExternalCredentialInput();
        input.developerName = CREDENTIAL;
        input.masterLabel = 'Sandbox Logins Tooling';
        input.authenticationProtocol = ConnectApi.CredentialAuthenticationProtocol.Oauth;
        input.authenticationProtocolVariant = ConnectApi.CredentialAuthenticationProtocolVariant.ClientCredentialsClientSecret;

        ConnectApi.ExternalCredentialParameterInput tokenEndpoint = new ConnectApi.ExternalCredentialParameterInput();
        tokenEndpoint.parameterName = 'AuthProviderUrl';
        tokenEndpoint.parameterType = ConnectApi.ExternalCredentialParameterType.AuthProviderUrl;
        tokenEndpoint.parameterValue = tokenUrl;
        input.parameters = new List<ConnectApi.ExternalCredentialParameterInput>{ tokenEndpoint };

        ConnectApi.ExternalCredentialPrincipalInput defaultPrincipal = new ConnectApi.ExternalCredentialPrincipalInput();
        defaultPrincipal.principalName = PRINCIPAL;
        defaultPrincipal.principalType = ConnectApi.CredentialPrincipalType.NamedPrincipal;
        defaultPrincipal.sequenceNumber = 1;
        input.principals = new List<ConnectApi.ExternalCredentialPrincipalInput>{ defaultPrincipal };

        ConnectApi.NamedCredentials.createExternalCredential(input);
    }

    /** Stores the key + secret on the principal (updates them if they were saved before). */
    @TestVisible
    private static void saveKeyAndSecret(String clientId, String clientSecret) {
        ConnectApi.CredentialInput input = new ConnectApi.CredentialInput();
        input.externalCredential = CREDENTIAL;
        input.principalName = PRINCIPAL;
        input.principalType = ConnectApi.CredentialPrincipalType.NamedPrincipal;
        input.authenticationProtocol = ConnectApi.CredentialAuthenticationProtocol.Oauth;
        input.authenticationProtocolVariant = ConnectApi.CredentialAuthenticationProtocolVariant.ClientCredentialsClientSecret;

        ConnectApi.CredentialValueInput idValue = new ConnectApi.CredentialValueInput();
        idValue.value = clientId;
        idValue.encrypted = false;
        ConnectApi.CredentialValueInput secretValue = new ConnectApi.CredentialValueInput();
        secretValue.value = clientSecret;
        secretValue.encrypted = true;
        input.credentials = new Map<String, ConnectApi.CredentialValueInput>{
            'clientId' => idValue,
            'clientSecret' => secretValue
        };

        try {
            ConnectApi.NamedCredentials.createCredential(input);
        } catch (Exception alreadySaved) {
            ConnectApi.NamedCredentials.updateCredential(input);
        }
    }

    @TestVisible
    private static void createNamedCredential(String orgDomain) {
        ConnectApi.NamedCredentialInput input = new ConnectApi.NamedCredentialInput();
        input.developerName = CREDENTIAL;
        input.masterLabel = 'Sandbox Logins Tooling';
        input.type = ConnectApi.NamedCredentialType.SecuredEndpoint;
        input.calloutUrl = orgDomain;

        ConnectApi.ExternalCredentialInput ref = new ConnectApi.ExternalCredentialInput();
        ref.developerName = CREDENTIAL;
        input.externalCredentials = new List<ConnectApi.ExternalCredentialInput>{ ref };

        ConnectApi.NamedCredentialCalloutOptionsInput options = new ConnectApi.NamedCredentialCalloutOptionsInput();
        options.generateAuthorizationHeader = true;
        options.allowMergeFieldsInHeader = false;
        options.allowMergeFieldsInBody = false;
        input.calloutOptions = options;

        ConnectApi.NamedCredentials.createNamedCredential(input);
    }

    /** Lets the Admin permission set use the principal (needed for Sync and the nightly job). */
    @TestVisible
    private static void grantAccess() {
        if (hasAccess()) {
            return;
        }
        List<Id> principals = principalIds();
        List<PermissionSet> admin = [SELECT Id FROM PermissionSet WHERE Name = :ADMIN_PERMISSION_SET LIMIT 1];
        if (principals.isEmpty() || admin.isEmpty()) {
            return;
        }
        insert new SetupEntityAccess(ParentId = admin[0].Id, SetupEntityId = principals[0]);
    }

    // ---------- Helpers ----------

    /**
     * Id of the "Default" principal on our External Credential (empty if it doesn't exist yet).
     * ExternalCredentialParameter isn't queryable from Apex SOQL, so ask ConnectApi instead.
     */
    @TestVisible
    private static List<Id> principalIds() {
        List<Id> ids = new List<Id>();
        ConnectApi.ExternalCredential ec;
        try {
            ec = ConnectApi.NamedCredentials.getExternalCredential(CREDENTIAL);
        } catch (Exception notThereYet) {
            return ids;
        }
        if (ec != null && ec.principals != null) {
            for (ConnectApi.ExternalCredentialPrincipal p : ec.principals) {
                if (p.principalName == PRINCIPAL && p.id != null) {
                    ids.add(p.id);
                }
            }
        }
        return ids;
    }

    private static Boolean hasAccess() {
        List<Id> principals = principalIds();
        if (principals.isEmpty()) {
            return false;
        }
        return ![
            SELECT Id FROM SetupEntityAccess
            WHERE Parent.Name = :ADMIN_PERMISSION_SET AND SetupEntityId IN :principals
            LIMIT 1
        ].isEmpty();
    }

    /** True if at least one active user has this permission set. */
    private static Boolean isAssigned(String permissionSetName) {
        return ![
            SELECT Id FROM PermissionSetAssignment
            WHERE PermissionSet.Name = :permissionSetName AND Assignee.IsActive = true
            LIMIT 1
        ].isEmpty();
    }

    private static CronTrigger nightlyJob() {
        List<CronTrigger> jobs = [
            SELECT Id, NextFireTime FROM CronTrigger
            WHERE CronJobDetail.Name = :SandboxRefreshChecker.JOB_NAME
            LIMIT 1
        ];
        return jobs.isEmpty() ? null : jobs[0];
    }

    private static AuraHandledException auraError(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}
