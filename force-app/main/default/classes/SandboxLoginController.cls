/**
 * Backs the "Sandbox Logins" page (LWC: sandboxLoginCards).
 * Reads Sandbox_Card__c records and works out whether each card is
 * ready to use or greyed out because the sandbox needs re-linking.
 */
public with sharing class SandboxLoginController {

    public static final String STATUS_READY = 'READY';
    public static final String STATUS_NEEDS_RELINK = 'NEEDS_RELINK';
    public static final String STATUS_NOT_SET_UP = 'NOT_SET_UP';
    public static final String STATUS_REFRESHING = 'REFRESHING';
    public static final String STATUS_NEEDS_CERT = 'NEEDS_CERT';
    public static final String STATUS_NEEDS_ACTIVATION = 'NEEDS_ACTIVATION';

    /** What one card on the page needs to know. */
    public class SandboxCard {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String sandboxName;
        @AuraEnabled public String description;
        @AuraEnabled public String loginUrl;
        @AuraEnabled public String sandboxUrl;
        @AuraEnabled public Datetime lastRefreshed;
        @AuraEnabled public Datetime lastLinked;
        @AuraEnabled public String sandboxType;
        @AuraEnabled public String refreshedBy;
        @AuraEnabled public String status;
        @AuraEnabled public String statusLabel;
        @AuraEnabled public Boolean canLogIn;
        @AuraEnabled public String visibleToGroup;
        /** Admins only: the card's login app exists but the permission sets don't all have access yet. */
        @AuraEnabled public Boolean needsAccessFix = false;
        /** The sandbox was refreshed/created after production got its Remote Site Setting, so it has a copy. */
        @AuraEnabled public Boolean remoteSiteInherited = false;
        /** Admins only: production sent a login into this sandbox at this time (since its last refresh). Ask if it worked. */
        @AuraEnabled public Datetime loginSentAt;
    }

    /** One choice in the "Visible to" picklist on a card. */
    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    /** All active cards, in sort order. */
    @AuraEnabled(cacheable=true)
    public static List<SandboxCard> getCards() {
        List<SandboxCard> cards = new List<SandboxCard>();
        Datetime certCreated = SandboxCertWatch.certificateCreated();
        Datetime remoteSiteCreated = SandboxCertWatch.remoteSiteCreated();
        for (Sandbox_Card__c rec : [
            SELECT Id, Name, Sandbox_Name__c, Description__c, IdP_Login_URL__c,
                   Sandbox_URL__c, Last_Refreshed__c, Last_Linked__c,
                   Sandbox_Type__c, Refreshed_By__r.Name, Refresh_In_Progress__c,
                   Needs_Activation__c, Visible_To_Group__c
            FROM Sandbox_Card__c
            WHERE Active__c = true
            WITH USER_MODE
            ORDER BY Sort_Order__c ASC NULLS LAST, Name ASC
        ]) {
            SandboxCard card = new SandboxCard();
            card.id = rec.Id;
            card.name = rec.Name;
            card.sandboxName = rec.Sandbox_Name__c;
            card.description = rec.Description__c;
            card.loginUrl = rec.IdP_Login_URL__c;
            card.sandboxUrl = rec.Sandbox_URL__c;
            card.lastRefreshed = rec.Last_Refreshed__c;
            card.lastLinked = rec.Last_Linked__c;
            card.sandboxType = typeLabel(rec.Sandbox_Type__c);
            card.refreshedBy = rec.Refreshed_By__r == null ? null : rec.Refreshed_By__r.Name;
            if (rec.Refresh_In_Progress__c) {
                card.status = STATUS_REFRESHING;
            } else if (rec.Needs_Activation__c) {
                card.status = STATUS_NEEDS_ACTIVATION;
            } else {
                card.status = computeStatus(rec.IdP_Login_URL__c, rec.Last_Refreshed__c, rec.Last_Linked__c);
            }
            // Linked before production switched certificates: the sandbox still has the old one.
            if (card.status == STATUS_READY && certCreated != null && rec.Last_Linked__c < certCreated) {
                card.status = STATUS_NEEDS_CERT;
            }
            card.statusLabel = statusLabel(card.status);
            card.canLogIn = card.status == STATUS_READY;
            card.visibleToGroup = rec.Visible_To_Group__c;
            card.remoteSiteInherited = remoteSiteCreated != null && rec.Last_Refreshed__c != null
                && rec.Last_Refreshed__c > remoteSiteCreated;
            cards.add(card);
        }
        markAccessFixes(cards);
        markLoginSightings(cards);
        return cards;
    }

    /** Admin answered "Yes, I'm in" after a test login: the card is Ready again. */
    @AuraEnabled
    public static void confirmLink(Id cardId) {
        stamp(cardId, Sandbox_Card__c.Last_Linked__c);
    }

    /**
     * Production's SAML metadata file (issuer, certificate, login addresses) for "New from Metadata File"
     * in a sandbox. Read through the app's Named Credential, so no Remote Site Setting is needed.
     */
    @AuraEnabled
    public static String getIdpMetadata() {
        if (!canManage()) {
            throw auraError('Only Empowered Sandbox Logins admins can download this.');
        }
        try {
            HttpRequest req = new HttpRequest();
            req.setEndpoint('callout:' + SandboxRefreshChecker.NAMED_CREDENTIAL + '/.well-known/samlidp.xml');
            req.setMethod('GET');
            req.setTimeout(30000);
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() >= 300 || !res.getBody().contains('EntityDescriptor')) {
                throw new CalloutException('HTTP ' + res.getStatusCode());
            }
            return res.getBody();
        } catch (Exception e) {
            throw auraError('Couldn\'t read production\'s SAML file. Is the Identity Provider enabled, and is the one-time setup on the '
                + 'Setup Guide connected? You can also open ' + URL.getOrgDomainUrl().toExternalForm()
                + '/.well-known/samlidp.xml in your browser and save it. (' + e.getMessage() + ')');
        }
    }

    /** For admins: when production has sent a login into a greyed-out card's sandbox, the page asks whether it worked. */
    private static void markLoginSightings(List<SandboxCard> cards) {
        if (cards.isEmpty() || !canManage()) {
            return;
        }
        try {
            List<Sandbox_Card__c> recs = new List<Sandbox_Card__c>();
            for (SandboxCard c : cards) {
                if (c.status != STATUS_READY && c.status != STATUS_REFRESHING && String.isNotBlank(c.sandboxUrl)) {
                    recs.add(new Sandbox_Card__c(Id = c.id, Sandbox_URL__c = c.sandboxUrl,
                        Last_Linked__c = c.lastLinked, Last_Refreshed__c = c.lastRefreshed));
                }
            }
            if (recs.isEmpty()) {
                return;
            }
            Map<Id, Datetime> seen = SandboxAutoLink.sightings(recs);
            for (SandboxCard c : cards) {
                c.loginSentAt = seen.get(c.id);
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.FINE, 'Login check skipped: ' + e.getMessage());
        }
    }

    /** For admins: flags cards whose login app (made by this app) is missing permission-set access. */
    private static void markAccessFixes(List<SandboxCard> cards) {
        if (cards.isEmpty() || !canManage()) {
            return;
        }
        try {
            Map<String, SandboxCard> cardByApp = new Map<String, SandboxCard>();
            for (SandboxCard c : cards) {
                if (c.loginUrl != null && c.loginUrl.contains('/idp/login?app=1O0')) {
                    cardByApp.put(SandboxLoginAppBuilder.appName(String.isNotBlank(c.sandboxName) ? c.sandboxName : c.name), c);
                }
            }
            if (cardByApp.isEmpty()) {
                return;
            }
            Map<Id, String> appNameById = new Map<Id, String>();
            for (ExternalClientApplication eca : [SELECT Id, DeveloperName FROM ExternalClientApplication WHERE DeveloperName IN :cardByApp.keySet()]) {
                appNameById.put(eca.Id, eca.DeveloperName);
            }
            Set<Id> permSets = new Map<Id, PermissionSet>([
                SELECT Id FROM PermissionSet WHERE Name IN ('Sandbox_Logins_Admin', 'Sandbox_Logins_User')
            ]).keySet();
            Map<Id, Integer> grants = new Map<Id, Integer>();
            for (SetupEntityAccess sea : [
                SELECT SetupEntityId FROM SetupEntityAccess
                WHERE SetupEntityId IN :appNameById.keySet() AND ParentId IN :permSets
            ]) {
                grants.put(sea.SetupEntityId, (grants.containsKey(sea.SetupEntityId) ? grants.get(sea.SetupEntityId) : 0) + 1);
            }
            for (Id appId : appNameById.keySet()) {
                Integer have = grants.containsKey(appId) ? grants.get(appId) : 0;
                cardByApp.get(appNameById.get(appId)).needsAccessFix = have < permSets.size();
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.FINE, 'Access check skipped: ' + e.getMessage());
        }
    }

    /** Production's login certificate and how soon it expires (admins only; null for others or if unknown). */
    @AuraEnabled(cacheable=true)
    public static SandboxCertWatch.Status getCertStatus() {
        return canManage() ? SandboxCertWatch.status() : null;
    }

    /** True if the current user may edit cards (shows the admin buttons). */
    @AuraEnabled(cacheable=true)
    public static Boolean canManage() {
        return Schema.SObjectType.Sandbox_Card__c.isUpdateable()
            && Schema.SObjectType.Sandbox_Card__c.fields.Last_Linked__c.isUpdateable()
            && Schema.SObjectType.Sandbox_Card__c.fields.Last_Refreshed__c.isUpdateable();
    }

    /** Public groups an admin can pick in "Visible to" (Name / DeveloperName). Empty for non-admins. */
    @AuraEnabled(cacheable=true)
    public static List<Option> getPublicGroups() {
        List<Option> options = new List<Option>();
        if (!canManage()) {
            return options;
        }
        for (Group g : [SELECT Name, DeveloperName FROM Group WHERE Type = 'Regular' ORDER BY Name]) {
            options.add(new Option(String.isBlank(g.Name) ? g.DeveloperName : g.Name, g.DeveloperName));
        }
        return options;
    }

    /** Admin picked a group in "Visible to". Blank = everyone with the app. */
    @AuraEnabled
    public static void setCardGroup(Id cardId, String groupDevName) {
        if (cardId == null) {
            throw auraError('No sandbox card was given.');
        }
        Sandbox_Card__c rec = new Sandbox_Card__c(
            Id = cardId,
            Visible_To_Group__c = String.isBlank(groupDevName) ? null : groupDevName.trim()
        );
        try {
            Database.update(rec, AccessLevel.USER_MODE);
        } catch (DmlException e) {
            throw auraError(e.getDmlMessage(0));
        } catch (Exception e) {
            throw auraError(e.getMessage());
        }
    }

    /** This org's My Domain URL, e.g. https://acme.my.salesforce.com (used by the Setup Guide). */
    @AuraEnabled(cacheable=true)
    public static String getOrgDomain() {
        return URL.getOrgDomainUrl().toExternalForm();
    }

    /** Admin clicked "Mark re-linked": SSO was set up again in the sandbox. */
    @AuraEnabled
    public static void markLinked(Id cardId) {
        stamp(cardId, Sandbox_Card__c.Last_Linked__c);
    }

    /** Admin clicked "Mark refreshed": the sandbox was just refreshed. */
    @AuraEnabled
    public static void markRefreshed(Id cardId) {
        stamp(cardId, Sandbox_Card__c.Last_Refreshed__c);
    }

    /**
     * "Sync sandboxes" button: asks production for its sandboxes and their latest
     * refresh dates right now. Adds cards for new sandboxes and updates refresh dates.
     * Returns a short message for the page.
     */
    @AuraEnabled
    public static String syncSandboxes() {
        SandboxRefreshChecker.SyncResult result;
        try {
            result = SandboxRefreshChecker.sync();
        } catch (Exception e) {
            throw auraError('Could not sync sandboxes. Is the Named Credential "'
                + SandboxRefreshChecker.NAMED_CREDENTIAL + '" set up? Details: ' + e.getMessage());
        }
        if (result.created == 0 && result.updated == 0) {
            return 'Everything is up to date.';
        }
        return 'Added ' + result.created + ' new sandbox card(s), updated ' + result.updated + '.';
    }

    /**
     * "Refresh sandbox" button. typedName must match the card's Sandbox Name,
     * because a refresh wipes the sandbox.
     */
    @AuraEnabled
    public static void refreshSandbox(Id cardId, String typedName) {
        try {
            SandboxRefreshChecker.startRefresh(cardId, typedName);
        } catch (Exception e) {
            throw auraError(e.getMessage());
        }
    }

    /**
     * "Step 1: Create a Login App": starts creating the production-side SAML app for this card's sandbox.
     * Returns the deploy ID; the page then calls finishLoginApp until it's done (about a minute).
     */
    @AuraEnabled
    public static String startLoginApp(Id cardId) {
        Sandbox_Card__c card = cardForApp(cardId);
        try {
            return SandboxLoginAppBuilder.start(card);
        } catch (Exception e) {
            throw auraError(e.getMessage());
        }
    }

    /** Checks the deploy; when it's done, approves the permission sets and puts the login link on the card. */
    @AuraEnabled
    public static SandboxLoginAppBuilder.Result finishLoginApp(Id cardId, String deployId) {
        Sandbox_Card__c card = cardForApp(cardId);
        try {
            return SandboxLoginAppBuilder.finish(card, deployId);
        } catch (Exception e) {
            throw auraError(e.getMessage());
        }
    }

    private static Sandbox_Card__c cardForApp(Id cardId) {
        if (cardId == null) {
            throw auraError('No sandbox card was given.');
        }
        if (!canManage()) {
            throw auraError('Only Empowered Sandbox Logins admins can create login apps.');
        }
        List<Sandbox_Card__c> cards = [
            SELECT Id, Name, Sandbox_Name__c, Sandbox_URL__c, IdP_Login_URL__c FROM Sandbox_Card__c WHERE Id = :cardId WITH USER_MODE
        ];
        if (cards.isEmpty()) {
            throw auraError('That sandbox card wasn\'t found.');
        }
        return cards[0];
    }

    /** DEVELOPER_PRO -> Developer Pro, PARTIAL -> Partial Copy, etc. */
    @TestVisible
    private static String typeLabel(String licenseType) {
        if (String.isBlank(licenseType)) {
            return null;
        }
        Map<String, String> labels = new Map<String, String>{
            'DEVELOPER' => 'Developer',
            'DEVELOPER_PRO' => 'Developer Pro',
            'PARTIAL' => 'Partial Copy',
            'FULL' => 'Full'
        };
        return labels.containsKey(licenseType)
            ? labels.get(licenseType)
            : licenseType.replace('_', ' ').toLowerCase().capitalize();
    }

    /**
     * The rule for greying out a card:
     *  - no IdP login URL yet            -> NOT_SET_UP
     *  - never linked                    -> NEEDS_RELINK
     *  - refreshed after it was linked   -> NEEDS_RELINK
     *  - otherwise                       -> READY
     */
    @TestVisible
    private static String computeStatus(String loginUrl, Datetime lastRefreshed, Datetime lastLinked) {
        if (String.isBlank(loginUrl)) {
            return STATUS_NOT_SET_UP;
        }
        if (lastLinked == null) {
            return STATUS_NEEDS_RELINK;
        }
        if (lastRefreshed != null && lastRefreshed > lastLinked) {
            return STATUS_NEEDS_RELINK;
        }
        return STATUS_READY;
    }

    @TestVisible
    private static String statusLabel(String status) {
        if (status == STATUS_READY) {
            return 'Ready';
        }
        if (status == STATUS_NEEDS_RELINK) {
            return 'Needs re-link';
        }
        if (status == STATUS_REFRESHING) {
            return 'Refresh in progress';
        }
        if (status == STATUS_NEEDS_CERT) {
            return 'Needs new certificate';
        }
        if (status == STATUS_NEEDS_ACTIVATION) {
            return 'Needs activation';
        }
        return 'Not set up';
    }

    private static void stamp(Id cardId, Schema.SObjectField field) {
        if (cardId == null) {
            throw auraError('No sandbox card was given.');
        }
        Sandbox_Card__c rec = new Sandbox_Card__c(Id = cardId);
        rec.put(field, System.now());
        try {
            Database.update(rec, AccessLevel.USER_MODE);
        } catch (Exception e) {
            throw auraError(e.getMessage());
        }
    }

    /** An error the page can show. setMessage makes getMessage() return our text, not "Script-thrown exception". */
    private static AuraHandledException auraError(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}
