/**
 * Test helper: a user who has the Sandbox_Logins_Admin permission set.
 * The code runs in "user mode" (it respects field security), so tests must
 * run as someone who can actually see the Sandbox Card fields.
 */
@IsTest
public class SandboxLoginTestData {

    private static final String LAST_NAME = 'SandboxLoginsTestAdmin';

    /** Call from @TestSetup. */
    public static void createAdmin() {
        // Runs as the current user so creating a User doesn't clash with
        // inserting normal records later ("mixed DML").
        System.runAs(new User(Id = UserInfo.getUserId())) {
            User u = new User(
                LastName = LAST_NAME,
                Alias = 'sbltest',
                Email = 'sandbox.logins.test@example.com',
                Username = 'sandbox.logins.' + System.currentTimeMillis() + '@example.com.test',
                ProfileId = UserInfo.getProfileId(),
                TimeZoneSidKey = 'America/Chicago',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US'
            );
            insert u;
            PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = 'Sandbox_Logins_Admin' LIMIT 1];
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        }
    }

    /** Call inside a test method: System.runAs(SandboxLoginTestData.admin()) { ... } */
    public static User admin() {
        return [SELECT Id FROM User WHERE LastName = :LAST_NAME LIMIT 1];
    }
}
