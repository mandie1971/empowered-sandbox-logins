@IsTest
private class SandboxCardSharingTest {

    private static final String GROUP_A = 'SBL_Test_Group_A';
    private static final String GROUP_B = 'SBL_Test_Group_B';

    @TestSetup
    static void makeData() {
        // Groups are "setup" records: insert them as the current user in their own
        // runAs block so they don't clash with the card inserts ("mixed DML").
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<Group>{
                new Group(Name = 'SBL Test Group A', DeveloperName = GROUP_A, Type = 'Regular'),
                new Group(Name = 'SBL Test Group B', DeveloperName = GROUP_B, Type = 'Regular')
            };
        }
    }

    @IsTest
    static void cardWithGroupIsSharedToThatGroup() {
        Test.startTest();
        Sandbox_Card__c card = new Sandbox_Card__c(Name = 'QA', Visible_To_Group__c = GROUP_A);
        insert card;
        Test.stopTest();

        List<Sandbox_Card__Share> shares = sharesFor(card.Id);
        Assert.areEqual(1, shares.size(), 'One share expected');
        Assert.areEqual(groupId(GROUP_A), shares[0].UserOrGroupId);
        Assert.areEqual('Read', shares[0].AccessLevel);
    }

    @IsTest
    static void blankGroupIsSharedToAllInternalUsers() {
        Test.startTest();
        Sandbox_Card__c card = new Sandbox_Card__c(Name = 'QA');
        insert card;
        Test.stopTest();

        List<Sandbox_Card__Share> shares = sharesFor(card.Id);
        Assert.areEqual(1, shares.size());
        Id everyone = [SELECT Id FROM Group WHERE Type = 'Organization' LIMIT 1].Id;
        Assert.areEqual(everyone, shares[0].UserOrGroupId);
    }

    @IsTest
    static void changingGroupSwapsTheShare() {
        Sandbox_Card__c card = new Sandbox_Card__c(Name = 'QA', Visible_To_Group__c = GROUP_A);
        insert card;

        Test.startTest();
        card.Visible_To_Group__c = GROUP_B;
        update card;
        Test.stopTest();

        List<Sandbox_Card__Share> shares = sharesFor(card.Id);
        Assert.areEqual(1, shares.size(), 'Old share should be gone');
        Assert.areEqual(groupId(GROUP_B), shares[0].UserOrGroupId);
    }

    @IsTest
    static void updateWithoutGroupChangeLeavesSharesAlone() {
        Sandbox_Card__c card = new Sandbox_Card__c(Name = 'QA', Visible_To_Group__c = GROUP_A);
        insert card;
        Id shareIdBefore = sharesFor(card.Id)[0].Id;

        Test.startTest();
        card.Description__c = 'Changed something else';
        update card;
        Test.stopTest();

        Assert.areEqual(shareIdBefore, sharesFor(card.Id)[0].Id, 'Share should not be rewritten');
    }

    @IsTest
    static void groupNameIsCaseInsensitive() {
        Sandbox_Card__c card = new Sandbox_Card__c(Name = 'QA', Visible_To_Group__c = GROUP_A.toLowerCase());
        insert card;
        Assert.areEqual(groupId(GROUP_A), sharesFor(card.Id)[0].UserOrGroupId);
    }

    @IsTest
    static void unknownGroupGivesError() {
        Test.startTest();
        Database.SaveResult result = Database.insert(
            new Sandbox_Card__c(Name = 'QA', Visible_To_Group__c = 'No_Such_Group_XYZ'), false);
        Test.stopTest();

        Assert.isFalse(result.isSuccess(), 'Insert should fail');
        Assert.isTrue(result.getErrors()[0].getMessage().contains('No public group'),
            result.getErrors()[0].getMessage());
    }

    @IsTest
    static void recalculateAllRebuildsMissingShares() {
        List<Sandbox_Card__c> cards = new List<Sandbox_Card__c>{
            new Sandbox_Card__c(Name = 'QA', Visible_To_Group__c = GROUP_A),
            new Sandbox_Card__c(Name = 'UAT')
        };
        insert cards;
        // Simulate shares going missing (e.g. cards created before this feature existed).
        delete [SELECT Id FROM Sandbox_Card__Share
                WHERE RowCause = :Schema.Sandbox_Card__Share.RowCause.Visible_To_Group__c];

        Test.startTest();
        SandboxCardSharing.recalculateAll();
        Test.stopTest();

        Assert.areEqual(groupId(GROUP_A), sharesFor(cards[0].Id)[0].UserOrGroupId);
        Assert.areEqual(1, sharesFor(cards[1].Id).size());
    }

    @IsTest
    static void bulkInsertWorks() {
        List<Sandbox_Card__c> cards = new List<Sandbox_Card__c>();
        for (Integer i = 0; i < 200; i++) {
            cards.add(new Sandbox_Card__c(Name = 'Card ' + i,
                Visible_To_Group__c = Math.mod(i, 2) == 0 ? GROUP_A : null));
        }
        Test.startTest();
        insert cards;
        Test.stopTest();

        Assert.areEqual(200, [SELECT COUNT() FROM Sandbox_Card__Share
            WHERE RowCause = :Schema.Sandbox_Card__Share.RowCause.Visible_To_Group__c]);
    }

    @IsTest
    static void emptyListDoesNothing() {
        SandboxCardSharing.sync(new List<Sandbox_Card__c>());
        SandboxCardSharing.sync(null);
        Assert.areEqual(0, [SELECT COUNT() FROM Sandbox_Card__Share
            WHERE RowCause = :Schema.Sandbox_Card__Share.RowCause.Visible_To_Group__c]);
    }

    private static List<Sandbox_Card__Share> sharesFor(Id cardId) {
        return [SELECT Id, UserOrGroupId, AccessLevel FROM Sandbox_Card__Share
                WHERE ParentId = :cardId
                AND RowCause = :Schema.Sandbox_Card__Share.RowCause.Visible_To_Group__c];
    }

    private static Id groupId(String devName) {
        return [SELECT Id FROM Group WHERE DeveloperName = :devName].Id;
    }
}
