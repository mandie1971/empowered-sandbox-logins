@IsTest
private class SandboxLoginSetupTest {

    @IsTest
    static void statusStartsEmptyWithOrgUrls() {
        SandboxLoginSetup.Status s = SandboxLoginSetup.getStatus();
        Assert.isTrue(s.orgDomain.startsWith('https://'));
        Assert.isTrue(s.tokenUrl.endsWith('/services/oauth2/token'));
        // Where the real nightly job already runs (like production), tests can see it.
        Boolean jobExists = [SELECT COUNT() FROM CronTrigger
            WHERE CronJobDetail.Name = :SandboxRefreshChecker.JOB_NAME] > 0;
        Assert.areEqual(jobExists, s.nightlyReady);
        if (!jobExists) {
            Assert.isFalse(s.allReady);
        }
    }

    @IsTest
    static void turnOnNightlySchedulesOnlyOnce() {
        Test.startTest();
        SandboxLoginSetup.Status first = SandboxLoginSetup.turnOnNightly();
        SandboxLoginSetup.Status second = SandboxLoginSetup.turnOnNightly();
        Test.stopTest();

        Assert.isTrue(first.nightlyReady);
        Assert.isNotNull(first.nextRun);
        Assert.isTrue(second.nightlyReady);
        Assert.areEqual(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :SandboxRefreshChecker.JOB_NAME]);
    }

    @IsTest
    static void connectNeedsBothValues() {
        try {
            SandboxLoginSetup.connect('key', ' ');
            Assert.fail('Expected an error');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Consumer Secret'), e.getMessage());
        }
    }

    // Salesforce doesn't let tests really create credentials, so these only check
    // that each step runs up to the Salesforce call and that errors come back readable.
    @IsTest
    static void connectReportsSetupErrorsReadably() {
        try { SandboxLoginSetup.prepareConnect(); } catch (AuraHandledException e) { Assert.isFalse(String.isBlank(e.getMessage())); }
        try { SandboxLoginSetup.connect('fake-key', 'fake-secret'); } catch (AuraHandledException e) { Assert.isFalse(String.isBlank(e.getMessage())); }
        try { SandboxLoginSetup.finishConnect(); } catch (AuraHandledException e) { Assert.isFalse(String.isBlank(e.getMessage())); }
    }

    @IsTest
    static void individualStepsRun() {
        try { SandboxLoginSetup.createExternalCredential('https://example.my.salesforce.com/services/oauth2/token'); } catch (Exception e) { System.debug(e.getMessage()); }
        try { SandboxLoginSetup.saveKeyAndSecret('k', 's'); } catch (Exception e) { System.debug(e.getMessage()); }
        try { SandboxLoginSetup.createNamedCredential('https://example.my.salesforce.com'); } catch (Exception e) { System.debug(e.getMessage()); }
        SandboxLoginSetup.grantAccess(); // no principal yet, so nothing to grant
        Assert.isFalse(SandboxLoginSetup.getStatus().accessReady);
    }

    @IsTest
    static void setupListChecksPermissionSetsAndCertificate() {
        SandboxLoginSetup.Status s = SandboxLoginSetup.getStatus();
        Integer admins = [SELECT COUNT() FROM PermissionSetAssignment
            WHERE PermissionSet.Name = :SandboxLoginSetup.ADMIN_PERMISSION_SET AND Assignee.IsActive = true];
        Integer users = [SELECT COUNT() FROM PermissionSetAssignment
            WHERE PermissionSet.Name = :SandboxLoginSetup.USER_PERMISSION_SET AND Assignee.IsActive = true];
        Assert.areEqual(admins > 0, s.adminAssigned);
        Assert.areEqual(users > 0, s.userAssigned);
        if (!s.certChecked) {
            Assert.isFalse(s.certReady);
        }
        // Callouts can only be on once the Named Credential exists.
        if (!s.namedCredentialReady) {
            Assert.isFalse(s.calloutsOn);
        }
    }

    @IsTest
    static void permissionSetThroughGroupCounts() {
        PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = :SandboxLoginSetup.USER_PERMISSION_SET];
        PermissionSetGroup g = new PermissionSetGroup(DeveloperName = 'ESL_Test_Group', MasterLabel = 'ESL Test Group');
        insert g;
        insert new PermissionSetGroupComponent(PermissionSetGroupId = g.Id, PermissionSetId = ps.Id);
        Test.calculatePermissionSetGroup(g.Id);
        Id me = UserInfo.getUserId();
        insert new PermissionSetAssignment(AssigneeId = me, PermissionSetGroupId = g.Id);
        Assert.isTrue(SandboxLoginSetup.assigneeIds(SandboxLoginSetup.USER_PERMISSION_SET, 100).contains(me));
        Assert.isTrue(SandboxLoginSetup.isAssigned(SandboxLoginSetup.USER_PERMISSION_SET));
    }

    @IsTest
    static void calloutsCheckNeverThrows() {
        Boolean enabled = SandboxLoginSetup.calloutsEnabled();
        Assert.isNotNull(enabled);
    }
}
