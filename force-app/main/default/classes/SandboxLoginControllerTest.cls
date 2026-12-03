@IsTest
private class SandboxLoginControllerTest {

    private static final String LOGIN_URL = 'https://example.my.salesforce.com/idp/login?app=0spXXXXXXXXXXXX';

    @TestSetup
    static void makeData() {
        SandboxLoginTestData.createAdmin();
        insert new List<Sandbox_Card__c>{
            new Sandbox_Card__c(Name = 'QA', Sandbox_Name__c = 'qa', Sort_Order__c = 1,
                IdP_Login_URL__c = LOGIN_URL,
                Last_Refreshed__c = System.now().addDays(-10),
                Last_Linked__c = System.now().addDays(-5)),
            new Sandbox_Card__c(Name = 'UAT', Sandbox_Name__c = 'uat', Sort_Order__c = 2,
                IdP_Login_URL__c = LOGIN_URL),
            new Sandbox_Card__c(Name = 'Hidden', Active__c = false)
        };
    }

    @IsTest
    static void getCardsReturnsActiveCardsInOrderWithStatus() {
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            List<SandboxLoginController.SandboxCard> cards = SandboxLoginController.getCards();
            Test.stopTest();

            Assert.areEqual(2, cards.size(), 'Inactive card should be hidden');
            Assert.areEqual('QA', cards[0].name);
            Assert.areEqual(SandboxLoginController.STATUS_READY, cards[0].status);
            Assert.isTrue(cards[0].canLogIn);
            Assert.areEqual(SandboxLoginController.STATUS_NEEDS_RELINK, cards[1].status, 'Never linked');
            Assert.isFalse(cards[1].canLogIn);
        }
    }

    @IsTest
    static void markRefreshedThenMarkLinkedFlipsStatus() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxLoginController.markRefreshed(qa.Id);
            Assert.areEqual(SandboxLoginController.STATUS_NEEDS_RELINK, statusOf(qa.Id), 'Refresh greys it out');

            // Make sure "linked" lands strictly after "refreshed".
            update new Sandbox_Card__c(Id = qa.Id, Last_Refreshed__c = System.now().addMinutes(-1));
            SandboxLoginController.markLinked(qa.Id);
            Test.stopTest();

            Assert.areEqual(SandboxLoginController.STATUS_READY, statusOf(qa.Id), 'Re-link makes it ready');
        }
    }

    @IsTest
    static void computeStatusCoversEveryCase() {
        Datetime now = System.now();
        Assert.areEqual(SandboxLoginController.STATUS_NOT_SET_UP,
            SandboxLoginController.computeStatus(null, null, now));
        Assert.areEqual(SandboxLoginController.STATUS_NEEDS_RELINK,
            SandboxLoginController.computeStatus(LOGIN_URL, null, null));
        Assert.areEqual(SandboxLoginController.STATUS_NEEDS_RELINK,
            SandboxLoginController.computeStatus(LOGIN_URL, now, now.addDays(-1)));
        Assert.areEqual(SandboxLoginController.STATUS_READY,
            SandboxLoginController.computeStatus(LOGIN_URL, now.addDays(-1), now));
        Assert.areEqual(SandboxLoginController.STATUS_READY,
            SandboxLoginController.computeStatus(LOGIN_URL, null, now));
        Assert.areEqual('Ready', SandboxLoginController.statusLabel(SandboxLoginController.STATUS_READY));
        Assert.areEqual('Needs re-link', SandboxLoginController.statusLabel(SandboxLoginController.STATUS_NEEDS_RELINK));
        Assert.areEqual('Not set up', SandboxLoginController.statusLabel(SandboxLoginController.STATUS_NOT_SET_UP));
        Assert.areEqual('Refresh in progress', SandboxLoginController.statusLabel(SandboxLoginController.STATUS_REFRESHING));
        Assert.areEqual('Partial Copy', SandboxLoginController.typeLabel('PARTIAL'));
        Assert.areEqual('Advanced dev', SandboxLoginController.typeLabel('ADVANCED_DEV'));
        Assert.isNull(SandboxLoginController.typeLabel(null));
    }

    @IsTest
    static void getOrgDomainReturnsHttpsUrl() {
        Assert.isTrue(SandboxLoginController.getOrgDomain().startsWith('https://'));
    }

    @IsTest
    static void refreshingCardShowsAsRefreshing() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        update new Sandbox_Card__c(Id = qa.Id, Refresh_In_Progress__c = true, Sandbox_Type__c = 'DEVELOPER',
            Refreshed_By__c = UserInfo.getUserId());
        System.runAs(SandboxLoginTestData.admin()) {
            Assert.areEqual(SandboxLoginController.STATUS_REFRESHING, statusOf(qa.Id));
            SandboxLoginController.SandboxCard c = SandboxLoginController.getCards()[0];
            Assert.areEqual('Developer', c.sandboxType);
            Assert.isNotNull(c.refreshedBy);
        }
    }

    @IsTest
    static void cardWaitingForActivationSaysSo() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        update new Sandbox_Card__c(Id = qa.Id, Needs_Activation__c = true);
        System.runAs(SandboxLoginTestData.admin()) {
            Assert.areEqual(SandboxLoginController.STATUS_NEEDS_ACTIVATION, statusOf(qa.Id));
        }
        Assert.areEqual('Needs activation',
            SandboxLoginController.statusLabel(SandboxLoginController.STATUS_NEEDS_ACTIVATION));
    }

    @IsTest
    static void refreshSandboxWithWrongNameGivesError() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxLoginController.refreshSandbox(qa.Id, 'nope');
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('match'), e.getMessage());
            }
        }
    }

    @IsTest
    static void canManageIsTrueForAdmin() {
        System.runAs(SandboxLoginTestData.admin()) {
            Assert.isTrue(SandboxLoginController.canManage());
        }
    }

    @IsTest
    static void markLinkedWithNoIdThrows() {
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxLoginController.markLinked(null);
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('No sandbox card'), e.getMessage());
            }
        }
    }

    @IsTest
    static void syncWithoutSetupGivesFriendlyError() {
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            // No mock set, so the callout fails like it would with no Named Credential.
            try {
                SandboxLoginController.syncSandboxes();
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Sandbox_Logins_Tooling'), e.getMessage());
            }
            Test.stopTest();
        }
    }

    @IsTest
    static void syncReturnsMessage() {
        Test.setMock(HttpCalloutMock.class, new NoRefreshes());
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            String message = SandboxLoginController.syncSandboxes();
            Test.stopTest();
            Assert.areEqual('Everything is up to date.', message);
        }
    }

    @IsTest
    static void syncReportsNewCards() {
        Test.setMock(HttpCalloutMock.class, new OneNewSandbox());
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            String message = SandboxLoginController.syncSandboxes();
            Test.stopTest();
            Assert.isTrue(message.startsWith('Added 1 new'), message);
        }
    }

    @IsTest
    static void getPublicGroupsListsRegularGroupsForAdmin() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new Group(Name = 'SBL Controller Test Group', DeveloperName = 'SBL_Controller_Test_Group', Type = 'Regular');
        }
        System.runAs(SandboxLoginTestData.admin()) {
            Boolean found = false;
            for (SandboxLoginController.Option o : SandboxLoginController.getPublicGroups()) {
                if (o.value == 'SBL_Controller_Test_Group') {
                    found = true;
                    Assert.areEqual('SBL Controller Test Group', o.label);
                }
            }
            Assert.isTrue(found, 'Test group should be offered');
        }
    }

    @IsTest
    static void setCardGroupSavesAndSharesThenClears() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new Group(Name = 'SBL Controller Test Group', DeveloperName = 'SBL_Controller_Test_Group', Type = 'Regular');
        }
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxLoginController.setCardGroup(qa.Id, 'SBL_Controller_Test_Group');
            Assert.areEqual('SBL_Controller_Test_Group', groupOf(qa.Id));
            SandboxLoginController.setCardGroup(qa.Id, '');
            Test.stopTest();
        }
        Assert.isNull([SELECT Visible_To_Group__c FROM Sandbox_Card__c WHERE Id = :qa.Id].Visible_To_Group__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Sandbox_Card__Share WHERE ParentId = :qa.Id
            AND RowCause = :Schema.Sandbox_Card__Share.RowCause.Visible_To_Group__c]);
    }

    @IsTest
    static void setCardGroupWithUnknownGroupGivesError() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxLoginController.setCardGroup(qa.Id, 'No_Such_Group_XYZ');
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('No public group'), e.getMessage());
            }
        }
    }

    @IsTest
    static void setCardGroupWithNoIdThrows() {
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxLoginController.setCardGroup(null, 'Anything');
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('No sandbox card'), e.getMessage());
            }
        }
    }

    private static String groupOf(Id cardId) {
        for (SandboxLoginController.SandboxCard c : SandboxLoginController.getCards()) {
            if (c.id == cardId) {
                return c.visibleToGroup;
            }
        }
        return null;
    }

    private class FakeMetadata implements HttpCalloutMock {
        Integer status;
        FakeMetadata(Integer status) { this.status = status; }
        public HttpResponse respond(HttpRequest req) {
            Assert.isTrue(req.getEndpoint().endsWith('/.well-known/samlidp.xml'), req.getEndpoint());
            HttpResponse res = new HttpResponse();
            res.setStatusCode(status);
            res.setBody(status == 200 ? '<md:EntityDescriptor entityID="x"/>' : 'nope');
            return res;
        }
    }

    @IsTest
    static void adminCanDownloadProductionSamlFile() {
        Test.setMock(HttpCalloutMock.class, new FakeMetadata(200));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            Assert.isTrue(SandboxLoginController.getIdpMetadata().contains('EntityDescriptor'));
            Test.stopTest();
        }
    }

    @IsTest
    static void samlFileErrorIsReadable() {
        Test.setMock(HttpCalloutMock.class, new FakeMetadata(404));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            try {
                SandboxLoginController.getIdpMetadata();
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('samlidp.xml'), e.getMessage());
            }
            Test.stopTest();
        }
    }

    private class OneNewSandbox implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            res.setBody(req.getEndpoint().contains('SandboxInfo')
                ? '{"size":1,"done":true,"records":[{"SandboxName":"brandnew","Description":null}]}'
                : '{"size":0,"done":true,"records":[]}');
            return res;
        }
    }

    private class NoRefreshes implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            res.setBody('{"size":0,"done":true,"records":[]}');
            return res;
        }
    }

    private static String statusOf(Id cardId) {
        for (SandboxLoginController.SandboxCard c : SandboxLoginController.getCards()) {
            if (c.id == cardId) {
                return c.status;
            }
        }
        return null;
    }
}
