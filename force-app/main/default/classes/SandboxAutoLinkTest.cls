@IsTest
private class SandboxAutoLinkTest {

    @TestSetup
    static void makeData() {
        SandboxLoginTestData.createAdmin();
        insert new List<Sandbox_Card__c>{
            // Refreshed after it was linked: greyed out until someone logs in again.
            new Sandbox_Card__c(Name = 'QA', Sandbox_URL__c = 'https://acme--qa.sandbox.my.salesforce.com',
                IdP_Login_URL__c = 'https://acme.my.salesforce.com/idp/login?app=1O0000000000001',
                Last_Linked__c = System.now().addDays(-10), Last_Refreshed__c = System.now().addDays(-2)),
            // No login since the refresh: stays as it is.
            new Sandbox_Card__c(Name = 'UAT', Sandbox_URL__c = 'https://acme--uat.sandbox.my.salesforce.com',
                Last_Linked__c = System.now().addDays(-10), Last_Refreshed__c = System.now().addDays(-2))
        };
    }

    private static IdpEventLog event(String url, Datetime ts) {
        return (IdpEventLog) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'SamlEntityUrl' => url, 'Timestamp' => ts, 'SsoType' => 'Saml', 'ErrorCode' => 'Success'
        }), IdpEventLog.class);
    }

    @IsTest
    static void sentLoginIsShownButOnlyYesMakesItReady() {
        Datetime loginTime = System.now().addHours(-1);
        SandboxAutoLink.testEvents = new List<IdpEventLog>{
            event('https://acme--qa.sandbox.my.salesforce.com/', loginTime),
            event('https://acme--uat.sandbox.my.salesforce.com', System.now().addDays(-5)) // before the refresh
        };
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            Map<String, SandboxLoginController.SandboxCard> byName = new Map<String, SandboxLoginController.SandboxCard>();
            for (SandboxLoginController.SandboxCard c : SandboxLoginController.getCards()) {
                byName.put(c.name, c);
            }
            // Production sent a login to QA after its refresh: the page asks; nothing is Ready yet.
            Assert.areEqual(loginTime, byName.get('QA').loginSentAt);
            Assert.areEqual(SandboxLoginController.STATUS_NEEDS_RELINK, byName.get('QA').status);
            Assert.isNull(byName.get('UAT').loginSentAt, 'That login was before the refresh');

            SandboxLoginController.confirmLink(qa.Id); // "Yes, I'm in"
            Test.stopTest();
        }
        Assert.isNotNull([SELECT Last_Linked__c FROM Sandbox_Card__c WHERE Id = :qa.Id].Last_Linked__c);
    }

    @IsTest
    static void runStillStampsForTheScript() {
        System.runAs(SandboxLoginTestData.admin()) {
            SandboxAutoLink.testEvents = new List<IdpEventLog>{ event('https://acme--qa.sandbox.my.salesforce.com', System.now()) };
            Assert.areEqual(1, SandboxAutoLink.run());
        }
    }

    @IsTest
    static void nothingToDoWithoutEvents() {
        System.runAs(SandboxLoginTestData.admin()) {
            SandboxAutoLink.testEvents = new List<IdpEventLog>();
            Assert.areEqual(0, SandboxAutoLink.run());
        }
    }

    @IsTest
    static void stampRules() {
        Datetime now = System.now();
        Assert.isFalse(SandboxAutoLink.needsStamp(null, null, null));
        Assert.isTrue(SandboxAutoLink.needsStamp(now, null, null));
        Assert.isFalse(SandboxAutoLink.needsStamp(now.addDays(-3), null, now.addDays(-2)), 'Before the refresh');
        Assert.isFalse(SandboxAutoLink.needsStamp(now.addDays(-3), now.addDays(-1), null), 'Already linked later');
        Assert.isTrue(SandboxAutoLink.needsStamp(now, now.addDays(-1), now.addDays(-2)));
    }
}
