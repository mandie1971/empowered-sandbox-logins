@IsTest
private class SandboxLoginAppBuilderTest {

    private static final String DEPLOY_ID = '0Af000000000001AAA';

    /** Answers like Salesforce's Metadata REST API and Tooling queries. */
    private class FakeSalesforce implements HttpCalloutMock {
        String deployStatus = 'Succeeded';
        Boolean done = true;
        Integer postStatus = 201;
        Boolean appExists = true;

        public HttpResponse respond(HttpRequest req) {
            Assert.isTrue(req.getEndpoint().startsWith('callout:Sandbox_Logins_Tooling/'), 'Uses the Named Credential');
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            String endpoint = EncodingUtil.urlDecode(req.getEndpoint(), 'UTF-8');
            if (req.getMethod() == 'POST') {
                Assert.isTrue(req.getHeader('Content-Type').startsWith('multipart/form-data'));
                res.setStatusCode(postStatus);
                res.setBody(postStatus < 300 ? '{"id":"' + DEPLOY_ID + '"}'
                    : '[{"message":"INSUFFICIENT_ACCESS","errorCode":"INSUFFICIENT_ACCESS"}]');
            } else if (endpoint.contains('FROM ExtlClntAppSamlPlcyCnfg')) {
                res.setBody(appExists ? '{"records":[{"Id":"1O0000000000001AAA"}]}' : '{"records":[]}');
            } else if (endpoint.contains('FROM ExternalClientApplication')) {
                res.setBody('{"records":[{"Id":"0xI000000000001AAA"}]}');
            } else {
                res.setBody('{"deployResult":{"done":' + done + ',"status":"' + deployStatus + '",'
                    + '"errorMessage":null,"details":{"componentFailures":'
                    + (deployStatus == 'Failed' ? '[{"fullName":"Sandbox_Login_qa","problem":"Bad thing"}]' : '[]') + '}}}');
            }
            return res;
        }
    }

    @TestSetup
    static void makeData() {
        SandboxLoginTestData.createAdmin();
        insert new Sandbox_Card__c(Name = 'QA', Sandbox_Name__c = 'qa',
            Sandbox_URL__c = 'https://acme--qa.sandbox.my.salesforce.com');
    }

    private static Sandbox_Card__c qa() {
        return [SELECT Id, Name, Sandbox_Name__c, Sandbox_URL__c, IdP_Login_URL__c FROM Sandbox_Card__c WHERE Name = 'QA'];
    }

    @IsTest
    static void startSendsDeployAndReturnsId() {
        SandboxLoginAppBuilder.orgHostOverride = 'acme.my.salesforce.com';
        FakeSalesforce fake = new FakeSalesforce();
        fake.appExists = false;
        Test.setMock(HttpCalloutMock.class, fake);
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            String id = SandboxLoginController.startLoginApp(qa().Id);
            Test.stopTest();
            Assert.areEqual(DEPLOY_ID, id);
        }
    }

    @IsTest
    static void startSkipsBuildWhenAppExists() {
        SandboxLoginAppBuilder.orgHostOverride = 'acme.my.salesforce.com';
        Test.setMock(HttpCalloutMock.class, new FakeSalesforce());
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            Assert.areEqual('', SandboxLoginController.startLoginApp(qa().Id), 'Already built: nothing to deploy');
            SandboxLoginAppBuilder.Result r = SandboxLoginController.finishLoginApp(qa().Id, '');
            Test.stopTest();
            Assert.isTrue(r.done);
            Assert.isTrue(r.loginUrl.endsWith('/idp/login?app=1O0000000000001'), r.loginUrl);
        }
    }

    @IsTest
    static void finishPutsLoginLinkOnCard() {
        Test.setMock(HttpCalloutMock.class, new FakeSalesforce());
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxLoginAppBuilder.Result r = SandboxLoginController.finishLoginApp(qa().Id, DEPLOY_ID);
            Test.stopTest();
            Assert.isTrue(r.done);
            Assert.isTrue(r.loginUrl.endsWith('/idp/login?app=1O0000000000001'), r.loginUrl);
            // No real External Client App exists in a test, so it explains the manual access step.
            Assert.isTrue(r.message.contains('linked to this card'), r.message);
            Assert.isTrue(r.message.contains('Permission Sets'), r.message);
            Assert.isFalse(r.granting);
        }
        Assert.isTrue(qa().IdP_Login_URL__c.endsWith('/idp/login?app=1O0000000000001'));
    }

    @IsTest
    static void finishWhileRunningSaysWait() {
        FakeSalesforce fake = new FakeSalesforce();
        fake.done = false;
        Test.setMock(HttpCalloutMock.class, fake);
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxLoginAppBuilder.Result r = SandboxLoginController.finishLoginApp(qa().Id, DEPLOY_ID);
            Assert.isFalse(r.done);
        }
        Assert.isNull(qa().IdP_Login_URL__c);
    }

    @IsTest
    static void failedDeployShowsProblems() {
        FakeSalesforce fake = new FakeSalesforce();
        fake.deployStatus = 'Failed';
        Test.setMock(HttpCalloutMock.class, fake);
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxLoginAppBuilder.Result r = SandboxLoginController.finishLoginApp(qa().Id, DEPLOY_ID);
            Assert.isTrue(r.done);
            Assert.isFalse(r.success);
            Assert.isTrue(r.message.contains('Bad thing'), r.message);
        }
    }

    @IsTest
    static void appNotThereYetSaysWait() {
        FakeSalesforce fake = new FakeSalesforce();
        fake.appExists = false;
        Test.setMock(HttpCalloutMock.class, fake);
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            SandboxLoginAppBuilder.Result r = SandboxLoginController.finishLoginApp(qa().Id, DEPLOY_ID);
            Assert.isTrue(r.message.contains('isn\'t there yet'), r.message);
        }
        Assert.isNull(qa().IdP_Login_URL__c);
    }

    @IsTest
    static void refusedDeployGivesError() {
        SandboxLoginAppBuilder.orgHostOverride = 'acme.my.salesforce.com';
        FakeSalesforce fake = new FakeSalesforce();
        fake.appExists = false;
        fake.postStatus = 403;
        Test.setMock(HttpCalloutMock.class, fake);
        System.runAs(SandboxLoginTestData.admin()) {
            Test.startTest();
            try {
                SandboxLoginController.startLoginApp(qa().Id);
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('INSUFFICIENT_ACCESS'), e.getMessage());
            }
        }
    }

    @IsTest
    static void outsideUrlIsRefused() {
        SandboxLoginAppBuilder.orgHostOverride = 'acme.my.salesforce.com';
        update new Sandbox_Card__c(Id = qa().Id, Sandbox_URL__c = 'https://evil.example.com');
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxLoginController.startLoginApp(qa().Id);
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Sandbox URL must look like'), e.getMessage());
            }
        }
    }

    @IsTest
    static void badDeployIdAndNoCardAreRefused() {
        System.runAs(SandboxLoginTestData.admin()) {
            try {
                SandboxLoginController.finishLoginApp(qa().Id, 'not an id!');
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('deploy ID isn'), e.getMessage());
            }
            try {
                SandboxLoginController.startLoginApp(null);
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('No sandbox card'), e.getMessage());
            }
        }
    }

    @IsTest
    static void grantRunsInItsOwnTransaction() {
        // Changing a card and then setup records in one transaction is what Salesforce refuses (MIXED_DML).
        update new Sandbox_Card__c(Id = qa().Id, Description__c = 'touched');
        Id fakeApp = '0xI000000000001AAA';
        Assert.isFalse(SandboxLoginAppBuilder.approvePermissionSets(fakeApp), 'Same transaction: fails softly, no exception');
        Assert.isFalse(SandboxLoginAppBuilder.isApproved(fakeApp));
        Test.startTest();
        System.enqueueJob(new SandboxLoginAppBuilder.GrantAccess(fakeApp));
        Test.stopTest(); // the background job runs here, separately; a fake app ID just fails softly
        Assert.isFalse(SandboxLoginAppBuilder.isApproved(fakeApp));
    }

    @IsTest
    static void piecesBuildTheRightThings() {
        Assert.areEqual('Sandbox_Login_my_sb_2', SandboxLoginAppBuilder.appName('my-sb 2'));
        Assert.isTrue(SandboxLoginAppBuilder.appName('a'.repeat(60)).length() <= 40);
        Blob zip = SandboxLoginAppBuilder.buildZip('Sandbox_Login_qa', 'Sandbox Login - qa',
            'https://acme--qa.sandbox.my.salesforce.com', 'https://acme.my.salesforce.com');
        Compression.ZipReader reader = new Compression.ZipReader(zip);
        String saml = reader.extract(reader.getEntry('extlClntAppSamlConfigurablePolicies/Sandbox_Login_qa_samlPlcy.ecaSamlPlcy')).toString();
        Assert.isTrue(saml.contains('<subjectType>UserId</subjectType>'));
        Assert.isTrue(saml.contains('<signingAlgorithmType>SHA256</signingAlgorithmType>'));
        Assert.isTrue(saml.contains('<acsUrl>https://acme--qa.sandbox.my.salesforce.com</acsUrl>'));
        Assert.isNotNull(reader.getEntry('package.xml'));
        Assert.isTrue(SandboxLoginAppBuilder.deployOptionsJson().contains('"rollbackOnError":true'));
        Assert.isTrue(SandboxLoginAppBuilder.multipart('{}', zip).size() > zip.size());
        Assert.areEqual('no details', SandboxLoginAppBuilder.errorText(''));
        Assert.areEqual('plain', SandboxLoginAppBuilder.errorText('plain'));
    }
}
