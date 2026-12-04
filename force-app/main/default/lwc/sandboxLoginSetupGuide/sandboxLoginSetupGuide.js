import { LightningElement } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getStatus from '@salesforce/apex/SandboxLoginSetup.getStatus';
import prepareConnect from '@salesforce/apex/SandboxLoginSetup.prepareConnect';
import connect from '@salesforce/apex/SandboxLoginSetup.connect';
import finishConnect from '@salesforce/apex/SandboxLoginSetup.finishConnect';
import turnOnNightly from '@salesforce/apex/SandboxLoginSetup.turnOnNightly';
import syncSandboxes from '@salesforce/apex/SandboxLoginController.syncSandboxes';
import LOGO from '@salesforce/resourceUrl/ESL_FullLogo';
import LINK_SCRIPT from '@salesforce/resourceUrl/Sandbox_Login_Link_Script';

export default class SandboxLoginSetupGuide extends LightningElement {
    status;
    clientId = '';
    clientSecret = '';
    isWorking = false;
    showReconnect = false;
    lastSyncMessage;

    connectedCallback() {
        this.loadStatus();
    }

    async loadStatus() {
        try {
            this.status = await getStatus();
        } catch (error) {
            this.toast('Could not read setup status', this.readError(error), 'error');
        }
    }

    // ----- values used in the page -----

    /**
     * The logo's shape is used as a stencil (CSS mask) filled with the brand color,
     * so it's purple in light mode and cream in Salesforce dark mode.
     */
    get logoStyle() {
        return `--esl-logo: url("${LOGO}")`;
    }

    get orgDomain() {
        return this.status ? this.status.orgDomain : 'https://yourdomain.my.salesforce.com';
    }

    /** Download link for the optional link-sandbox.sh script. */
    get scriptUrl() {
        return LINK_SCRIPT;
    }

    /** Production's SAML metadata, used by "New from Metadata URL" in each sandbox. */
    get metadataUrl() {
        return `${this.orgDomain}/.well-known/samlidp.xml`;
    }

    get exampleSandboxUrl() {
        return this.orgDomain.replace('.my.salesforce.com', '--SANDBOXNAME.sandbox.my.salesforce.com');
    }

    get allReady() {
        return this.status && this.status.allReady;
    }

    // Key + secret are saved and the connection works (the nightly job may still be off).
    get connected() {
        const s = this.status;
        return s && s.externalCredentialReady && s.namedCredentialReady;
    }

    get showConnectForm() {
        return this.status && (!this.connected || this.showReconnect);
    }

    get connectDisabled() {
        return this.isWorking || !this.clientId || !this.clientSecret;
    }

    // ----- the setup list: each row checks itself -----

    row(done) {
        return {
            open: !done,
            boxClass: done ? 'box box-done' : 'box',
            stateClass: done ? 'state state-done' : 'state state-todo',
            stateText: done ? 'Done' : 'Not yet'
        };
    }

    get adminRow() {
        return this.row(this.status && this.status.adminAssigned);
    }

    get userRow() {
        return this.row(this.status && this.status.userAssigned);
    }

    get idpRow() {
        return this.row(this.status && this.status.certReady);
    }

    get keyRow() {
        return this.row(this.connected);
    }

    get calloutsRow() {
        return this.row(this.calloutsOn);
    }

    get calloutsOn() {
        return this.status && this.status.calloutsOn;
    }

    /** The callouts setting is on the Named Credential, which Connect makes. */
    get calloutsWaitsForKey() {
        return !this.connected;
    }

    /** The certificate is read by the sync, which needs the key and secret and callouts first. */
    get idpWaitsForKey() {
        return this.status && !this.status.certChecked && !this.allReady && !this.connected;
    }

    get idpWaitsForCallouts() {
        return this.status && !this.status.certChecked && !this.allReady && this.connected && !this.calloutsOn;
    }

    /** "Create the app" steps only when the Sandbox Logins Refresh Check app doesn't exist yet. */
    get showCreateAppSteps() {
        return this.status && !this.status.refreshCheckAppExists;
    }

    // Step numbers continue after "Create the app" when those steps show.
    get runAsStart() {
        return this.showCreateAppSteps ? 5 : 1;
    }

    get copyKeyStart() {
        return this.runAsStart + 2;
    }

    get doneCount() {
        const s = this.status || {};
        return [s.adminAssigned, s.userAssigned, this.connected, s.calloutsOn, s.certReady].filter(Boolean).length;
    }

    // ----- actions -----

    handleIdChange(event) {
        this.clientId = event.target.value;
    }

    handleSecretChange(event) {
        this.clientSecret = event.target.value;
    }

    toggleReconnect() {
        this.showReconnect = !this.showReconnect;
    }

    // Three separate calls on purpose: Salesforce won't make a callout (the sync)
    // in the same transaction as setup changes.
    async handleConnect() {
        this.isWorking = true;
        try {
            // Three separate calls: Salesforce won't save a key into an External Credential
            // created in the same transaction.
            this.status = await prepareConnect();
            this.status = await connect({ clientId: this.clientId, clientSecret: this.clientSecret });
            this.status = await finishConnect();
            this.clientSecret = '';
            this.showReconnect = false;
            if (!this.status.calloutsOn) {
                // Salesforce makes the Named Credential with callouts off; the admin turns them on.
                this.toast('Key and secret saved', 'Next: turn on callouts (the next row), then click Run a test sync.', 'info');
                return;
            }
            this.lastSyncMessage = await syncSandboxes();
            this.status = await turnOnNightly();
            this.showReconnect = false;
            await this.loadStatus(); // the sync also reads the certificate
            this.toast('Connected', 'Test sync worked: ' + this.lastSyncMessage, 'success');
        } catch (error) {
            this.toast('Setup not finished', this.readError(error), 'error');
            await this.loadStatus();
        } finally {
            this.isWorking = false;
        }
    }

    async handleTestSync() {
        this.isWorking = true;
        try {
            // First put back the Admin access and the nightly job if a deploy removed them,
            // then sync (separate calls: no callout after setup changes in one transaction).
            this.status = await turnOnNightly();
            this.lastSyncMessage = await syncSandboxes();
            await this.loadStatus(); // the sync also reads the certificate
            this.toast('Sync worked', this.lastSyncMessage, 'success');
        } catch (error) {
            this.toast('Sync failed', this.readError(error), 'error');
        } finally {
            this.isWorking = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    readError(error) {
        return error?.body?.message || error?.message || 'Unknown error';
    }
}