/**
 * Keeps the per-sandbox login apps out of the App Launcher. Everyone logs in from the
 * cards on the Logins tab, so the App Launcher tiles are only clutter.
 *
 * A login app is one named "Sandbox_Login" (the original hand-made one) or "Sandbox_Login_<sandbox>"
 * (made by Create a Login App, the script, or by hand). "Sandbox_Logins" (this app) and
 * "Sandbox_Logins_Refresh_Check" don't match, because the character after "Login" must be "_".
 *
 * Hiding applies to everyone (Salesforce has no per-user setting). It never deletes anything
 * and never fails the caller: problems are only logged.
 */
public with sharing class SandboxLoginAppHider {

    /** Hides every login app that is still showing in the App Launcher. Returns how many it hid. */
    public static Integer hideLoginApps() {
        Integer hidden = 0;
        try {
            for (AppMenuItem item : [
                SELECT Id, Name FROM AppMenuItem
                WHERE IsVisible = true
                AND Type IN ('ExternalClientApplication', 'ConnectedApplication')
                AND (Name = 'Sandbox_Login' OR Name LIKE 'Sandbox\\_Login\\_%')
            ]) {
                if (isLoginApp(item.Name)) {
                    // Tests only count: this setting may not roll back after a test.
                    if (!Test.isRunningTest()) {
                        AppLauncher.AppMenu.setAppVisibility(item.Id, false);
                    }
                    hidden++;
                }
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Could not hide login apps from the App Launcher: ' + e.getMessage());
        }
        return hidden;
    }

    /** Double check of the name rule (SOQL LIKE escaping is easy to get wrong). */
    @TestVisible
    private static Boolean isLoginApp(String name) {
        return name == 'Sandbox_Login' || (name != null && name.startsWith('Sandbox_Login_'));
    }

    /** Runs the hiding in its own transaction (after Create a Login App). */
    public class Job implements Queueable {
        public void execute(QueueableContext ctx) {
            hideLoginApps();
        }
    }
}
