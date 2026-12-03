/**
 * Decides who can see each Sandbox Card.
 *
 * Sandbox_Card__c is Private, so people only see cards that are shared with them.
 * For every card we keep exactly one "Visible to Group" share:
 *   - Visible_To_Group__c filled in -> Read access for that public group
 *   - Visible_To_Group__c blank     -> Read access for All Internal Users
 * Admins (View All in their permission set) and the card owner always see it.
 *
 * "without sharing" because writing share rows is a system job: the person who
 * saves a card may not own it, and share rows can't be written in user mode.
 */
public without sharing class SandboxCardSharing {

    /** Called by the trigger and by recalculateAll(). */
    public static void sync(List<Sandbox_Card__c> cards) {
        if (cards == null || cards.isEmpty()) {
            return;
        }

        // 1. Collect the group developer names we need to look up (one query, not one per card).
        Set<String> devNames = new Set<String>();
        for (Sandbox_Card__c card : cards) {
            if (String.isNotBlank(card.Visible_To_Group__c)) {
                devNames.add(card.Visible_To_Group__c.trim());
            }
        }
        Map<String, Id> groupIdByDevName = new Map<String, Id>();
        if (!devNames.isEmpty()) {
            for (Group g : [SELECT Id, DeveloperName FROM Group
                            WHERE Type = 'Regular' AND DeveloperName IN :devNames]) {
                // Lower-case keys so "QA_Team" and "qa_team" both match.
                groupIdByDevName.put(g.DeveloperName.toLowerCase(), g.Id);
            }
        }
        Id everyoneId = allInternalUsersId();

        // 2. Work out the new share for each card (or an error if the group doesn't exist).
        Set<Id> cardIds = new Set<Id>();
        List<Sandbox_Card__Share> toInsert = new List<Sandbox_Card__Share>();
        for (Sandbox_Card__c card : cards) {
            Id groupId;
            if (String.isBlank(card.Visible_To_Group__c)) {
                groupId = everyoneId;
            } else {
                groupId = groupIdByDevName.get(card.Visible_To_Group__c.trim().toLowerCase());
                if (groupId == null) {
                    card.addError(Sandbox_Card__c.Visible_To_Group__c,
                        'No public group has the developer name "' + card.Visible_To_Group__c
                        + '". Use the group\'s API name (Setup > Public Groups), or leave this blank to show the card to everyone.');
                    continue;
                }
            }
            cardIds.add(card.Id);
            toInsert.add(new Sandbox_Card__Share(
                ParentId = card.Id,
                UserOrGroupId = groupId,
                AccessLevel = 'Read',
                RowCause = Schema.Sandbox_Card__Share.RowCause.Visible_To_Group__c
            ));
        }
        if (cardIds.isEmpty()) {
            return;
        }

        // 3. Swap old shares for new ones. Only touches shares this class made (our RowCause),
        //    never the owner's share or anything an admin shared by hand.
        delete [SELECT Id FROM Sandbox_Card__Share
                WHERE ParentId IN :cardIds
                AND RowCause = :Schema.Sandbox_Card__Share.RowCause.Visible_To_Group__c];
        insert toInsert;
    }

    /** Re-apply sharing to every card. Run once after installing, or if shares get out of step. */
    public static void recalculateAll() {
        sync([SELECT Id, Visible_To_Group__c FROM Sandbox_Card__c]);
    }

    /** The cards (from an update) whose Visible_To_Group__c changed. */
    public static List<Sandbox_Card__c> groupChanged(List<Sandbox_Card__c> newCards, Map<Id, Sandbox_Card__c> oldMap) {
        List<Sandbox_Card__c> changed = new List<Sandbox_Card__c>();
        for (Sandbox_Card__c card : newCards) {
            Sandbox_Card__c old = oldMap.get(card.Id);
            if (old == null || card.Visible_To_Group__c != old.Visible_To_Group__c) {
                changed.add(card);
            }
        }
        return changed;
    }

    private static Id allInternalUsersId() {
        return [SELECT Id FROM Group WHERE Type = 'Organization' LIMIT 1].Id;
    }
}
