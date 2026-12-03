/**
 * The nightly schedule for the refresh check.
 * Salesforce won't let one class be both Schedulable and Queueable, and
 * scheduled Apex can't make callouts, so this just starts the Queueable.
 * Start it once with: SandboxRefreshChecker.scheduleNightly();
 */
public with sharing class SandboxRefreshSchedule implements Schedulable {
    public void execute(SchedulableContext context) {
        System.enqueueJob(new SandboxRefreshChecker());
    }
}
