/**
 * Keeps each Sandbox Card's sharing in step with its "Visible to Group" field.
 * All the logic lives in SandboxCardSharing; this trigger only decides which cards to pass.
 */
trigger SandboxCardTrigger on Sandbox_Card__c (after insert, after update) {
    if (Trigger.isInsert) {
        SandboxCardSharing.sync(Trigger.new);
    } else {
        SandboxCardSharing.sync(SandboxCardSharing.groupChanged(Trigger.new, Trigger.oldMap));
    }
}
