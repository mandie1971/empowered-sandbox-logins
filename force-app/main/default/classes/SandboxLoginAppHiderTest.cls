@IsTest
private class SandboxLoginAppHiderTest {

    @IsTest
    static void onlyLoginAppNamesMatch() {
        Assert.isTrue(SandboxLoginAppHider.isLoginApp('Sandbox_Login'));
        Assert.isTrue(SandboxLoginAppHider.isLoginApp('Sandbox_Login_UAT'));
        Assert.isFalse(SandboxLoginAppHider.isLoginApp('Sandbox_Logins'));
        Assert.isFalse(SandboxLoginAppHider.isLoginApp('Sandbox_Logins_Refresh_Check'));
        Assert.isFalse(SandboxLoginAppHider.isLoginApp('Stripe_for_Salesforce'));
        Assert.isFalse(SandboxLoginAppHider.isLoginApp(null));
    }

    @IsTest
    static void hidingNeverThrows() {
        Test.startTest();
        Integer hidden = SandboxLoginAppHider.hideLoginApps();
        System.enqueueJob(new SandboxLoginAppHider.Job());
        Test.stopTest();
        Assert.isTrue(hidden >= 0);
    }
}
