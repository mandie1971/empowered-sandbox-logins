@IsTest
private class SandboxCertWatchTest {

    private static final String CERT_NAME = 'Test_IdP_Cert_2027';

    /** Answers like production: SAML metadata with a certificate, and a Tooling list of certificates. */
    private class FakeProd implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            if (req.getEndpoint().contains('samlidp.xml')) {
                // Real certificates carry their name (CN=...); this stand-in does too.
                String cert = EncodingUtil.base64Encode(Blob.valueOf('xx CN=' + CERT_NAME + ' OU=00D yy'));
                res.setBody('<md:EntityDescriptor><ds:X509Certificate>\n' + cert + '\n</ds:X509Certificate></md:EntityDescriptor>');
            } else {
                res.setBody('{"records":['
                    + '{"DeveloperName":"Old_Cert","ExpirationDate":"2025-02-01T12:00:00.000+0000","CreatedDate":"2024-02-01T12:00:00.000+0000"},'
                    + '{"DeveloperName":"' + CERT_NAME + '","ExpirationDate":"2027-11-25T12:00:00.000+0000","CreatedDate":"2026-11-25T18:40:49.000+0000"}]}');
            }
            return res;
        }
    }

    @TestSetup
    static void makeData() {
        SandboxLoginTestData.createAdmin();
    }

    private static SandboxCertWatch.Info info(Integer daysFromNow) {
        SandboxCertWatch.Info i = new SandboxCertWatch.Info();
        i.name = CERT_NAME;
        i.expires = System.now().addDays(daysFromNow).addHours(1);
        i.created = System.now().addDays(-300);
        return i;
    }

    @IsTest
    static void fetchFindsTheIdpCertificate() {
        Test.setMock(HttpCalloutMock.class, new FakeProd());
        Test.startTest();
        SandboxCertWatch.Info i = SandboxCertWatch.fetch();
        Test.stopTest();
        Assert.areEqual(CERT_NAME, i.name);
        Assert.areEqual(Datetime.newInstanceGmt(2027, 11, 25, 12, 0, 0), i.expires);
    }

    @IsTest
    static void noCertificateMeansNothing() {
        Assert.isNull(SandboxCertWatch.idpCertificate('<xml/>'));
        Assert.isNull(SandboxCertWatch.idpCertificate(null));
        SandboxCertWatch.save(null);
        Assert.isNull(SandboxCertWatch.status());
    }

    @IsTest
    static void levelsFollowDaysLeft() {
        SandboxCertWatch.save(info(100));
        Assert.areEqual(SandboxCertWatch.LEVEL_OK, SandboxCertWatch.status().level);
        SandboxCertWatch.save(info(45));
        Assert.areEqual(SandboxCertWatch.LEVEL_WARN, SandboxCertWatch.status().level);
        SandboxCertWatch.save(info(10));
        Assert.areEqual(SandboxCertWatch.LEVEL_DANGER, SandboxCertWatch.status().level);
        Assert.areEqual(CERT_NAME, SandboxCertWatch.status().name);
    }

    @IsTest
    static void remindersGoOutOnceAt30And7Days() {
        Test.startTest();
        SandboxCertWatch.save(info(60));
        Assert.areEqual(0, Limits.getEmailInvocations(), 'Too early for a reminder');
        SandboxCertWatch.save(info(25));
        Assert.areEqual(1, Limits.getEmailInvocations(), '30-day reminder');
        SandboxCertWatch.save(info(24));
        Assert.areEqual(1, Limits.getEmailInvocations(), 'Not sent twice');
        SandboxCertWatch.save(info(5));
        Assert.areEqual(2, Limits.getEmailInvocations(), '7-day reminder');
        Test.stopTest();
        Assert.areEqual(CERT_NAME + ':30,7', Sandbox_Login_Settings__c.getOrgDefaults().Cert_Reminders_Sent__c);
    }

    @IsTest
    static void newCertificateStartsRemindersOver() {
        SandboxCertWatch.save(info(5));
        SandboxCertWatch.Info renewed = info(365);
        renewed.name = 'Renewed_Cert';
        SandboxCertWatch.save(renewed);
        Assert.areEqual('Renewed_Cert:', Sandbox_Login_Settings__c.getOrgDefaults().Cert_Reminders_Sent__c);
    }

    private class FakeRemoteSites implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            String domain = URL.getOrgDomainUrl().toExternalForm();
            res.setBody('{"records":['
                + '{"EndpointUrl":"https://elsewhere.example.com","CreatedDate":"2020-01-01T00:00:00.000+0000"},'
                + '{"EndpointUrl":"' + domain + '/","CreatedDate":"2026-12-01T22:04:49.000+0000"}]}');
            return res;
        }
    }

    @IsTest
    static void remoteSiteDateDecidesWhetherSandboxesInheritIt() {
        Test.setMock(HttpCalloutMock.class, new FakeRemoteSites());
        Test.startTest();
        Datetime created = SandboxCertWatch.fetchRemoteSiteCreated();
        Test.stopTest();
        Assert.areEqual(Datetime.newInstanceGmt(2026, 12, 1, 22, 4, 49), created);
        SandboxCertWatch.saveRemoteSiteCreated(created);
        SandboxCertWatch.save(info(100)); // second save in the same transaction must not clash
        Assert.areEqual(created, SandboxCertWatch.remoteSiteCreated());

        insert new List<Sandbox_Card__c>{
            new Sandbox_Card__c(Name = 'RefreshedAfter', Last_Refreshed__c = created.addDays(1)),
            new Sandbox_Card__c(Name = 'RefreshedBefore', Last_Refreshed__c = created.addDays(-1))
        };
        System.runAs(SandboxLoginTestData.admin()) {
            for (SandboxLoginController.SandboxCard c : SandboxLoginController.getCards()) {
                Assert.areEqual(c.name == 'RefreshedAfter', c.remoteSiteInherited, c.name);
            }
        }
    }

    @IsTest
    static void adminSeesBannerDataAndOldLinksAreFlagged() {
        SandboxCertWatch.Info i = info(10);
        i.created = System.now().addDays(-1);
        SandboxCertWatch.save(i);
        insert new List<Sandbox_Card__c>{
            new Sandbox_Card__c(Name = 'Old', IdP_Login_URL__c = 'https://acme.my.salesforce.com/idp/login?app=1', Last_Linked__c = System.now().addDays(-5)),
            new Sandbox_Card__c(Name = 'New', IdP_Login_URL__c = 'https://acme.my.salesforce.com/idp/login?app=2', Last_Linked__c = System.now())
        };
        System.runAs(SandboxLoginTestData.admin()) {
            Assert.areEqual(SandboxCertWatch.LEVEL_DANGER, SandboxLoginController.getCertStatus().level);
            Map<String, String> statusByName = new Map<String, String>();
            for (SandboxLoginController.SandboxCard c : SandboxLoginController.getCards()) {
                statusByName.put(c.name, c.status);
            }
            Assert.areEqual(SandboxLoginController.STATUS_NEEDS_CERT, statusByName.get('Old'));
            Assert.areEqual(SandboxLoginController.STATUS_READY, statusByName.get('New'));
            Assert.areEqual('Needs new certificate', SandboxLoginController.statusLabel(SandboxLoginController.STATUS_NEEDS_CERT));
        }
    }
}
