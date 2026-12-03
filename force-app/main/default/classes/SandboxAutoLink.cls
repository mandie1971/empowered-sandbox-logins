/**
 * Production keeps a log of every login it sends into a sandbox (IdpEventLog).
 *
 * Production only knows it SENT the login, not whether the sandbox accepted it (a sandbox without its
 * SAML setting shows an "SSO Error"). So a sighting never makes a card Ready by itself: the card asks
 * the admin "Did you land inside?" and only a Yes stamps Last Linked (see SandboxLoginController.confirmLink).
 *
 *   sightings(cards) - card Id -> newest login production sent to that sandbox since its last refresh/link
 *   run()            - older behaviour (stamps directly); kept for the optional script's use, not called by the app
 *
 * Never deletes anything.
 */
public with sharing class SandboxAutoLink {

    /** Card Id -> newest login production sent to its sandbox after its last refresh and last link. */
    public static Map<Id, Datetime> sightings(List<Sandbox_Card__c> cards) {
        Map<Id, Datetime> result = new Map<Id, Datetime>();
        Map<String, Datetime> lastSuccessByUrl = lastSuccessfulLogins();
        if (lastSuccessByUrl.isEmpty()) {
            return result;
        }
        for (Sandbox_Card__c card : cards) {
            Datetime sent = lastSuccessByUrl.get(normalize(card.Sandbox_URL__c));
            if (needsStamp(sent, card.Last_Linked__c, card.Last_Refreshed__c)) {
                result.put(card.Id, sent);
            }
        }
        return result;
    }

    /** Returns how many cards were marked linked. */
    public static Integer run() {
        Map<String, Datetime> lastSuccessByUrl = lastSuccessfulLogins();
        if (lastSuccessByUrl.isEmpty()) {
            return 0;
        }
        List<Sandbox_Card__c> toUpdate = new List<Sandbox_Card__c>();
        for (Sandbox_Card__c card : [
            SELECT Id, Sandbox_URL__c, Last_Linked__c, Last_Refreshed__c
            FROM Sandbox_Card__c
            WHERE Sandbox_URL__c != null
            WITH USER_MODE
        ]) {
            Datetime success = lastSuccessByUrl.get(normalize(card.Sandbox_URL__c));
            if (needsStamp(success, card.Last_Linked__c, card.Last_Refreshed__c)) {
                toUpdate.add(new Sandbox_Card__c(Id = card.Id, Last_Linked__c = success));
            }
        }
        if (!toUpdate.isEmpty()) {
            Database.update(toUpdate, AccessLevel.USER_MODE);
        }
        return toUpdate.size();
    }

    /** A login counts if it came after the last refresh and after the card was last marked linked. */
    @TestVisible
    private static Boolean needsStamp(Datetime success, Datetime lastLinked, Datetime lastRefreshed) {
        return success != null
            && (lastRefreshed == null || success > lastRefreshed)
            && (lastLinked == null || success > lastLinked);
    }

    /** Sandbox URL -> newest successful SAML login production sent there (last 30 days). */
    @TestVisible
    private static Map<String, Datetime> lastSuccessfulLogins() {
        Map<String, Datetime> result = new Map<String, Datetime>();
        List<IdpEventLog> events = Test.isRunningTest() ? testEvents : null;
        if (events == null) try {
            events = [
                SELECT SamlEntityUrl, Timestamp
                FROM IdpEventLog
                WHERE SsoType = 'Saml' AND ErrorCode = 'Success' AND Timestamp = LAST_N_DAYS:30
                ORDER BY Timestamp DESC
                LIMIT 2000
            ];
        } catch (Exception noAccess) {
            // Only admins can read the log; everyone else simply doesn't auto-link.
            return result;
        }
        for (IdpEventLog e : events) {
            String key = normalize(e.SamlEntityUrl);
            if (key != null && !result.containsKey(key)) {
                result.put(key, e.Timestamp);
            }
        }
        return result;
    }

    /** IdpEventLog can't be inserted in tests, so tests hand in their own rows. */
    @TestVisible
    private static List<IdpEventLog> testEvents;

    private static String normalize(String url) {
        return String.isBlank(url) ? null : url.trim().removeEnd('/').toLowerCase();
    }
}
