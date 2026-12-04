@IsTest
private class SandboxRefreshCheckerTest {

    /**
     * Fake SandboxProcess reply, newest first (like the real one):
     *  - dev1: a refresh is running now (newest row Processing), older one Completed
     *  - qa: newest Completed (activated by the running user), older Deleted + Completed
     *  - uat: one Completed, no ActivatedDate (falls back to EndDate)
     */
    private static String processReply() {
        String me = UserInfo.getUserId();
        return '{"size":7,"done":true,"records":['
            + '{"SandboxName":"dev1","Status":"Processing","StartDate":"2026-11-25T10:00:00.000+0000","EndDate":null,"ActivatedDate":null,"ActivatedById":null},'
            + '{"SandboxName":"qa","Status":"Completed","StartDate":"2026-11-20T08:00:00.000+0000","EndDate":"2026-11-20T09:00:00.000+0000","ActivatedDate":"2026-11-20T12:00:00.000+0000","ActivatedById":"' + me + '","SandboxOrganization":"00DNEWQA0000001"},'
            + '{"SandboxName":"dev1","Status":"Completed","StartDate":"2026-11-21T07:00:00.000+0000","EndDate":"2026-11-21T08:00:00.000+0000","ActivatedDate":null,"ActivatedById":null},'
            + '{"SandboxName":"QA","Status":"Completed","StartDate":"2026-11-01T09:00:00.000+0000","EndDate":"2026-11-01T10:00:00.000+0000","ActivatedDate":null,"ActivatedById":null},'
            + '{"SandboxName":"uat","Status":"Completed","StartDate":"2026-10-05T07:00:00.000+0000","EndDate":"2026-10-05T08:00:00.000+0000","ActivatedDate":null,"ActivatedById":null,"SandboxOrganization":"00DNEWUAT000001"},'
            + '{"SandboxName":"qa","Status":"Deleted","StartDate":"2016-01-01T07:00:00.000+0000","EndDate":"2016-01-01T08:00:00.000+0000","ActivatedDate":"2016-01-01T09:00:00.000+0000","ActivatedById":null},'
            + '{"SandboxName":"ghost","Status":"Deleted","StartDate":"2016-08-09T07:00:00.000+0000","EndDate":null,"ActivatedDate":null,"ActivatedById":null}'
            + ']}';
    }

    // Fake SandboxInfo reply: the sandboxes that exist now. dev1 has no card yet.
    private static final String INFO_REPLY =
        '{"size":4,"done":true,"records":['
        + '{"Id":"0GQ000000000004AAA","SandboxName":"ghost","Description":null,"LicenseType":"DEVELOPER_PRO"},'
        + '{"Id":"0GQ000000000001AAA","SandboxName":"qa","Description":"Old QA","LicenseType":"DEVELOPER"},'
        + '{"Id":"0GQ000000000002AAA","SandboxName":"uat","Description":null,"LicenseType":"PARTIAL"},'
        + '{"Id":"0GQ000000000003AAA","SandboxName":"dev1","Description":"Developer sandbox","LicenseType":"DEVELOPER_PRO"}'
        + ']}';

    /** Answers like the Tooling API. */
    private class FakeTooling implements HttpCalloutMock {
        Integer status;
        String errorBody = '[{"message":"Session expired","errorCode":"INVALID_SESSION_ID"}]';
        FakeTooling(Integer status) {
            this.status = status;
        }
        public HttpResponse respond(HttpRequest req) {
            Assert.isTrue(req.getEndpoint().startsWith('callout:Sandbox_Logins_Tooling/'), 'Uses the Named Credential');
            HttpResponse res = new HttpResponse();
            res.setStatusCode(status);
            if (status >= 300) {
                res.setBody(errorBody);
            } else if (req.getEndpoint().contains('_HttpMethod=PATCH')) {
                Assert.areEqual('POST', req.getMethod());
                Assert.isTrue(req.getBody().contains('LicenseType'));
                Assert.isTrue(req.getBody().contains('"AutoActivate":true'), 'Card refreshes activate on their own');
            } else if (req.getEndpoint().contains('SandboxInfo')) {
                res.setBody(INFO_REPLY);
            } else {
                res.setBody(processReply());
            }
            return res;
        }
    }

    @TestSetup
    static void makeData() {
        SandboxLoginTestData.createAdmin();
        insert new List<Sandbox_Card__c>{
            new Sandbox_Card__c(Name = 'QA', Sandbox_Name__c = 'qa',
                IdP_Login_URL__c = 'https://example.my.salesforce.com/idp/login?app=0spXXXXXXXXXXXX',
                Last_Linked__c = Datetime.newInstanceGmt(2026, 11, 10, 0, 0, 0)),
            // No Sandbox Name typed: should be matched by its title and filled in.
            // It already knows about a NEWER refresh, so the date must not go backwards.
            new Sandbox_Card__c(Name = 'UAT',
                Last_Refreshed__c = Datetime.newInstanceGmt(2026, 10, 30, 0, 0, 0))
        };
    }

    @IsTest
    static void syncFillsDatesTypesAndCreatesNewCards() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(200));
        SandboxRefreshChecker.SyncResult result;
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            result = SandboxRefreshChecker.sync();
            Test.stopTest();
        }

        Assert.areEqual(1, result.created, 'dev1 gets a new card');
        Assert.areEqual(2, result.updated, 'QA and UAT');

        Sandbox_Card__c qa = [SELECT Last_Refreshed__c, Refreshed_By__c, Sandbox_Type__c, Sandbox_Info_Id__c, Refresh_In_Progress__c
                              FROM Sandbox_Card__c WHERE Name = 'QA'];
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 20, 12, 0, 0), qa.Last_Refreshed__c,
            'Newest Completed refresh, using ActivatedDate; the Deleted row is ignored');
        Assert.areEqual(SandboxLoginTestData.admin().Id, qa.Refreshed_By__c, 'The fake reply names the admin who ran the sync');
        Assert.areEqual('DEVELOPER', qa.Sandbox_Type__c);
        Assert.areEqual('0GQ000000000001AAA', qa.Sandbox_Info_Id__c);
        Assert.isFalse(qa.Refresh_In_Progress__c);
        Assert.areEqual('https://example.my.salesforce.com/idp/login?app=0spXXXXXXXXXXXX',
            [SELECT IdP_Login_URL__c FROM Sandbox_Card__c WHERE Name = 'QA'].IdP_Login_URL__c,
            'A URL without ?so= is never changed');

        Sandbox_Card__c uat = [SELECT Sandbox_Name__c, Last_Refreshed__c, Sandbox_Type__c FROM Sandbox_Card__c WHERE Name = 'UAT'];
        Assert.areEqual('uat', uat.Sandbox_Name__c);
        Assert.areEqual('PARTIAL', uat.Sandbox_Type__c);
        Assert.areEqual(Datetime.newInstanceGmt(2026, 10, 30, 0, 0, 0), uat.Last_Refreshed__c, 'Never goes backwards');

        Sandbox_Card__c dev1 = [SELECT Sandbox_Name__c, Description__c, Last_Refreshed__c, Refresh_In_Progress__c, Sandbox_Type__c, Active__c
                                FROM Sandbox_Card__c WHERE Name = 'dev1'];
        Assert.areEqual('Developer sandbox', dev1.Description__c);
        Assert.areEqual(Datetime.newInstanceGmt(2026, 11, 21, 8, 0, 0), dev1.Last_Refreshed__c, 'Older Completed row, EndDate');
        Assert.isTrue(dev1.Refresh_In_Progress__c, 'Newest row is still running');
        Assert.areEqual('DEVELOPER_PRO', dev1.Sandbox_Type__c);
        Assert.isTrue(dev1.Active__c);
    }

    @IsTest
    static void syncPutsNewOrgIdIntoLoginUrlAfterRefresh() {
        Sandbox_Card__c uat = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'UAT'];
        update new Sandbox_Card__c(Id = uat.Id,
            IdP_Login_URL__c = 'https://example--uat.sandbox.my.salesforce.com/?so=00DOLDUAT000001');
        Test.setMock(HttpCalloutMock.class, new FakeTooling(200));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxRefreshChecker.sync();
            Test.stopTest();
        }
        Assert.areEqual('https://example--uat.sandbox.my.salesforce.com?so=00DNEWUAT000001',
            [SELECT IdP_Login_URL__c FROM Sandbox_Card__c WHERE Id = :uat.Id].IdP_Login_URL__c);
    }

    @IsTest
    static void loginUrlForOrgOnlyChangesSoUrls() {
        String base = 'https://acme--qa.sandbox.my.salesforce.com';
        Assert.areEqual(base + '?so=00DNEW000000001',
            SandboxRefreshChecker.loginUrlForOrg(base + '?so=00DOLD000000001', '00DNEW000000001AAA'), '18-char ID is cut to 15');
        Assert.areEqual(base + '?so=00DNEW000000001',
            SandboxRefreshChecker.loginUrlForOrg(base + '/?so=00DOLD000000001', '00DNEW000000001'), 'Trailing slash removed');
        Assert.isNull(SandboxRefreshChecker.loginUrlForOrg(base + '?so=00DSAME00000001', '00DSAME00000001'), 'Same org: no change');
        Assert.areEqual(base + '?so=00Dsame00000001',
            SandboxRefreshChecker.loginUrlForOrg(base + '?so=00DSAME00000001', '00Dsame00000001'), 'Case matters in org IDs');
        Assert.isNull(SandboxRefreshChecker.loginUrlForOrg('https://acme.my.salesforce.com/idp/login?app=0sp000000000001', '00DNEW000000001'));
        Assert.isNull(SandboxRefreshChecker.loginUrlForOrg(null, '00DNEW000000001'));
        Assert.isNull(SandboxRefreshChecker.loginUrlForOrg(base + '?so=00DOLD000000001', null));
    }

    @IsTest
    static void deletedSandboxGetsNoCardAndOldCardIsHidden() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(200));
        System.runAs(SandboxLoginTestData.admin()) {
            Sandbox_Card__c old = new Sandbox_Card__c(Name = 'ghost', Sandbox_Name__c = 'ghost', Active__c = true);
            insert old;
            Test.startTest();
            SandboxRefreshChecker.sync();
            Test.stopTest();
            Assert.areEqual(1, [SELECT COUNT() FROM Sandbox_Card__c WHERE Sandbox_Name__c = 'ghost'], 'No second card');
            Assert.isFalse([SELECT Active__c FROM Sandbox_Card__c WHERE Id = :old.Id].Active__c, 'Hidden, not deleted');
        }
    }

    @IsTest
    static void parseRefreshesMarksDeletedSandboxGone() {
        Assert.isTrue(SandboxRefreshChecker.parseRefreshes(processReply()).get('ghost').gone);
        Assert.isFalse(SandboxRefreshChecker.parseRefreshes(processReply()).get('qa').gone, 'Old Deleted row is not the newest');
    }

    @IsTest
    static void secondSyncChangesNothing() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(200));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxRefreshChecker.SyncResult first = SandboxRefreshChecker.sync();
            // Run the save step again with the same data (no new callouts after a save).
            SandboxRefreshChecker.SyncResult second = SandboxRefreshChecker.applyChanges(
                SandboxRefreshChecker.parseSandboxes(INFO_REPLY),
                SandboxRefreshChecker.parseRefreshes(processReply()),
                'acme.my.salesforce.com');
            Test.stopTest();
            Assert.areEqual(1, first.created);
            Assert.areEqual(0, second.created);
            Assert.areEqual(0, second.updated);
        }
        Assert.areEqual(3, [SELECT COUNT() FROM Sandbox_Card__c]);
    }

    @IsTest
    static void refreshAfterLinkGreysOutTheCard() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(200));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxRefreshChecker.sync();
            Test.stopTest();

            Boolean found = false;
            for (SandboxLoginController.SandboxCard c : SandboxLoginController.getCards()) {
                if (c.name == 'QA') {
                    found = true;
                    Assert.areEqual(SandboxLoginController.STATUS_NEEDS_RELINK, c.status);
                }
                if (c.name == 'dev1') {
                    Assert.areEqual(SandboxLoginController.STATUS_REFRESHING, c.status);
                }
            }
            Assert.isTrue(found);
        }
    }

    @IsTest
    static void runningStatuses() {
        Assert.isTrue(SandboxRefreshChecker.isRunning('Processing'));
        Assert.isTrue(SandboxRefreshChecker.isRunning('Activating'));
        Assert.isFalse(SandboxRefreshChecker.isRunning('Completed'));
        Assert.isFalse(SandboxRefreshChecker.isRunning('Deleted'));
        Assert.isFalse(SandboxRefreshChecker.isRunning('Deleting'));
        Assert.isFalse(SandboxRefreshChecker.isRunning('Discarded'));
        Assert.isFalse(SandboxRefreshChecker.isRunning(null));
    }

    @IsTest
    static void pendingActivationIsNotARunningRefresh() {
        String json = '{"size":2,"done":true,"records":['
            + '{"SandboxName":"uat","Status":"Pending Activation","StartDate":"2026-12-01T07:00:00.000+0000","EndDate":"2026-12-01T09:00:00.000+0000","ActivatedDate":null,"ActivatedById":null},'
            + '{"SandboxName":"uat","Status":"Completed","StartDate":"2026-10-05T07:00:00.000+0000","EndDate":"2026-10-05T08:00:00.000+0000","ActivatedDate":"2026-10-05T08:00:00.000+0000","ActivatedById":null}'
            + ']}';
        Map<String, SandboxRefreshChecker.RefreshFacts> facts = SandboxRefreshChecker.parseRefreshes(json);
        Assert.isTrue(facts.get('uat').needsActivation);
        Assert.isFalse(facts.get('uat').inProgress);
        Assert.isTrue(SandboxRefreshChecker.isPendingActivation('Pending Activation'));
        Assert.isFalse(SandboxRefreshChecker.isPendingActivation('Completed'));
        Assert.isFalse(SandboxRefreshChecker.isPendingActivation(null));

        Map<String, SandboxRefreshChecker.SandboxRow> none = new Map<String, SandboxRefreshChecker.SandboxRow>();
        System.runAs(SandboxLoginTestData.admin()) {
            SandboxRefreshChecker.applyChanges(none, facts, 'acme.my.salesforce.com');
        }
        Assert.isTrue([SELECT Needs_Activation__c FROM Sandbox_Card__c WHERE Name = 'UAT'].Needs_Activation__c);
    }

    @IsTest
    static void sandboxUrlIsBuiltFromProductionDomain() {
        Assert.areEqual('https://acme--uat.sandbox.my.salesforce.com',
            SandboxRefreshChecker.sandboxUrl('acme.my.salesforce.com', 'UAT'));
        Assert.isNull(SandboxRefreshChecker.sandboxUrl('acme--uat.sandbox.my.salesforce.com', 'dev1'),
            'Unknown when running inside a sandbox');
        Assert.isNull(SandboxRefreshChecker.sandboxUrl(null, 'dev1'));
    }

    @IsTest
    static void readsSalesforceErrors() {
        Assert.areEqual('Bad thing', SandboxRefreshChecker.readSalesforceError('[{"message":"Bad thing"}]'));
        Assert.areEqual('boom', SandboxRefreshChecker.readSalesforceError('boom'));
        Assert.areEqual('', SandboxRefreshChecker.readSalesforceError(null));
    }

    @IsTest
    static void errorReplyThrows() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(401));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            try {
                SandboxRefreshChecker.sync();
                Assert.fail('Expected an error');
            } catch (SandboxRefreshChecker.RefreshCheckException e) {
                Assert.isTrue(e.getMessage().contains('Session expired'), e.getMessage());
            }
            Test.stopTest();
        }
    }

    @IsTest
    static void notFoundMeansNoSandboxesWhenRunningInASandbox() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(404));
        Boolean inSandbox = SandboxRefreshChecker.isSandbox();
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            try {
                SandboxRefreshChecker.SyncResult result = SandboxRefreshChecker.sync();
                Assert.isTrue(inSandbox, 'Only a sandbox treats 404 as empty');
                Assert.areEqual(0, result.created);
            } catch (SandboxRefreshChecker.RefreshCheckException e) {
                Assert.isFalse(inSandbox, 'Production reports 404 as an error');
            }
            Test.stopTest();
        }
    }

    // ---------- Refresh sandbox ----------

    @IsTest
    static void startRefreshNeedsTheRightName() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxRefreshChecker.startRefresh(qa.Id, 'uat');
                Assert.fail('Expected an error');
            } catch (SandboxRefreshChecker.RefreshCheckException e) {
                Assert.isTrue(e.getMessage().contains('doesn\'t match'));
            }
        }
    }

    @IsTest
    static void startRefreshNeedsASyncFirst() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxRefreshChecker.startRefresh(qa.Id, 'QA');
                Assert.fail('Expected an error');
            } catch (SandboxRefreshChecker.RefreshCheckException e) {
                Assert.isTrue(e.getMessage().contains('Sync sandboxes first'));
            }
        }
    }

    @IsTest
    static void startRefreshCallsSalesforceAndFlagsTheCard() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        update new Sandbox_Card__c(Id = qa.Id, Sandbox_Type__c = 'DEVELOPER', Sandbox_Info_Id__c = '0GQ000000000001AAA');
        Test.setMock(HttpCalloutMock.class, new FakeTooling(204));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxRefreshChecker.startRefresh(qa.Id, ' qa ');
            Test.stopTest();
        }
        Assert.isTrue([SELECT Refresh_In_Progress__c FROM Sandbox_Card__c WHERE Id = :qa.Id].Refresh_In_Progress__c);
    }

    /** Answers the template lookup for a Partial Copy, then checks the template is sent with the refresh. */
    private class FakePartial implements HttpCalloutMock {
        String templateId;
        Boolean refreshSent = false;
        FakePartial(String templateId) {
            this.templateId = templateId;
        }
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            if (req.getEndpoint().contains('_HttpMethod=PATCH')) {
                Assert.isTrue(req.getBody().contains('"TemplateId":"' + templateId + '"'), req.getBody());
                Assert.isTrue(req.getBody().contains('"ApexClassId":"01p000000000001AAA"'), req.getBody());
                refreshSent = true;
                res.setStatusCode(204);
            } else {
                res.setStatusCode(200);
                res.setBody(JSON.serialize(new Map<String, Object>{
                    'Id' => '0GQ000000000001AAA', 'TemplateId' => templateId, 'ApexClassId' => '01p000000000001AAA'
                }));
            }
            return res;
        }
    }

    @IsTest
    static void startRefreshSendsThePartialCopyTemplate() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        update new Sandbox_Card__c(Id = qa.Id, Sandbox_Type__c = 'PARTIAL', Sandbox_Info_Id__c = '0GQ000000000001AAA');
        FakePartial fake = new FakePartial('1ps000000000001AAA');
        Test.setMock(HttpCalloutMock.class, fake);
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxRefreshChecker.startRefresh(qa.Id, 'qa');
            Test.stopTest();
        }
        Assert.isTrue(fake.refreshSent);
        Assert.isTrue([SELECT Refresh_In_Progress__c FROM Sandbox_Card__c WHERE Id = :qa.Id].Refresh_In_Progress__c);
    }

    @IsTest
    static void startRefreshPartialCopyWithoutTemplateExplains() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        update new Sandbox_Card__c(Id = qa.Id, Sandbox_Type__c = 'PARTIAL', Sandbox_Info_Id__c = '0GQ000000000001AAA');
        Test.setMock(HttpCalloutMock.class, new FakePartial(null));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            try {
                SandboxRefreshChecker.startRefresh(qa.Id, 'qa');
                Assert.fail('Expected an error');
            } catch (SandboxRefreshChecker.RefreshCheckException e) {
                Assert.isTrue(e.getMessage().contains('no sandbox template'), e.getMessage());
            }
            Test.stopTest();
        }
    }

    @IsTest
    static void startRefreshReportsSalesforceErrors() {
        Sandbox_Card__c qa = [SELECT Id FROM Sandbox_Card__c WHERE Name = 'QA'];
        update new Sandbox_Card__c(Id = qa.Id, Sandbox_Type__c = 'DEVELOPER', Sandbox_Info_Id__c = '0GQ000000000001AAA');
        FakeTooling tooSoon = new FakeTooling(400);
        tooSoon.errorBody = '[{"message":"You can refresh this sandbox again in 1 day","errorCode":"FIELD_CUSTOM_VALIDATION_EXCEPTION"}]';
        Test.setMock(HttpCalloutMock.class, tooSoon);
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            try {
                SandboxRefreshChecker.startRefresh(qa.Id, 'qa');
                Assert.fail('Expected an error');
            } catch (SandboxRefreshChecker.RefreshCheckException e) {
                Assert.isTrue(e.getMessage().contains('again in 1 day'), e.getMessage());
            }
            Test.stopTest();
        }
        Assert.isFalse([SELECT Refresh_In_Progress__c FROM Sandbox_Card__c WHERE Id = :qa.Id].Refresh_In_Progress__c);
    }

    // ---------- Running it ----------

    @IsTest
    static void queueableRunsTheSync() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(200));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            System.enqueueJob(new SandboxRefreshChecker());
            Test.stopTest();
        }
        Sandbox_Card__c qa = [SELECT Last_Refreshed__c FROM Sandbox_Card__c WHERE Name = 'QA'];
        Assert.isNotNull(qa.Last_Refreshed__c, 'Queueable ran the sync');
    }

    @IsTest
    static void queueableSwallowsErrors() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(500));
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            System.enqueueJob(new SandboxRefreshChecker());
            Test.stopTest();
        }
        Assert.isNull([SELECT Last_Refreshed__c FROM Sandbox_Card__c WHERE Name = 'QA'].Last_Refreshed__c);
    }

    @IsTest
    static void scheduleNightlyCreatesJob() {
        Test.setMock(HttpCalloutMock.class, new FakeTooling(200));
        // In an org where the real nightly job is already running (like production),
        // tests can see it and can't schedule a second job with the same name.
        // So: if it's there, just check it exists; otherwise schedule one and check it.
        Boolean alreadyScheduled = existingJobCount() > 0;
        Test.startTest();
        String jobId = alreadyScheduled ? null : SandboxRefreshChecker.scheduleNightly();
        // Run the scheduled class directly too, so its one line is covered.
        new SandboxRefreshSchedule().execute(null);
        Test.stopTest();

        if (alreadyScheduled) {
            Assert.areEqual(1, existingJobCount(), 'The existing nightly job should still be the only one');
        } else {
            CronTrigger ct = [SELECT CronExpression FROM CronTrigger WHERE Id = :jobId];
            Assert.areEqual('0 0 2 * * ?', ct.CronExpression);
        }
    }

    private static Integer existingJobCount() {
        return [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :SandboxRefreshChecker.JOB_NAME];
    }
}
