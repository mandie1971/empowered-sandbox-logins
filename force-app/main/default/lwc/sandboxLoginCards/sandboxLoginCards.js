import { LightningElement, api, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getCards from '@salesforce/apex/SandboxLoginController.getCards';
import canManage from '@salesforce/apex/SandboxLoginController.canManage';
import confirmLink from '@salesforce/apex/SandboxLoginController.confirmLink';
import getIdpMetadata from '@salesforce/apex/SandboxLoginController.getIdpMetadata';
import LINK_SCRIPT from '@salesforce/resourceUrl/Sandbox_Login_Link_Script';
import refreshSandbox from '@salesforce/apex/SandboxLoginController.refreshSandbox';
import syncSandboxes from '@salesforce/apex/SandboxLoginController.syncSandboxes';
import getPublicGroups from '@salesforce/apex/SandboxLoginController.getPublicGroups';
import setCardGroup from '@salesforce/apex/SandboxLoginController.setCardGroup';
import getOrgDomain from '@salesforce/apex/SandboxLoginController.getOrgDomain';
import getCertStatus from '@salesforce/apex/SandboxLoginController.getCertStatus';
import startLoginApp from '@salesforce/apex/SandboxLoginController.startLoginApp';
import finishLoginApp from '@salesforce/apex/SandboxLoginController.finishLoginApp';
import LOGO from '@salesforce/resourceUrl/ESL_FullLogo';

const HINTS = {
    NEEDS_RELINK: 'This sandbox was refreshed (or never linked), so its single sign-on has to be set up again. An admin can do this in a few minutes.',
    NOT_SET_UP: 'This sandbox isn\'t set up for one-click login yet. An admin can do it from this card.',
    REFRESHING: 'A refresh is running. When it finishes, the single sign-on setup in the sandbox needs redoing.',
    NEEDS_ACTIVATION: 'Refreshed in Setup but not activated yet.',
    NEEDS_CERT: 'Production switched to a new login certificate after this sandbox was linked. An admin needs to give the sandbox the new certificate.'
};

const BADGES = {
    READY: 'badge-ready',
    NEEDS_RELINK: 'badge-attention',
    NOT_SET_UP: 'badge-attention',
    NEEDS_CERT: 'badge-attention',
    NEEDS_ACTIVATION: 'badge-attention',
    REFRESHING: 'badge-info'
};

export default class SandboxLoginCards extends LightningElement {
    @api title = 'Empowered Sandbox Logins';

    canManage = false;
    isChecking = false;
    confirmingId;
    confirmText = '';
    isRefreshing = false;
    errorMessage;
    rawCards;
    wiredCardsResult;
    groupOptions = [{ label: 'Everyone with the app', value: '' }];
    orgDomain;
    relinkOpenId;
    certStatus;
    creatingAppId;

    @wire(getCards)
    wiredCards(result) {
        this.wiredCardsResult = result;
        if (result.data) {
            this.rawCards = result.data;
            this.errorMessage = undefined;
        } else if (result.error) {
            this.rawCards = [];
            this.errorMessage = this.readError(result.error);
        }
    }

    @wire(canManage)
    wiredCanManage({ data }) {
        this.canManage = data === true;
        if (this.canManage) {
            this.checkForNewLogins();
        }
    }

    scriptUrl = LINK_SCRIPT;
    lastLinkCheck = 0;
    onFocus = () => this.checkForNewLogins();

    connectedCallback() {
        // Coming back from a test login in another tab: see whether it worked.
        window.addEventListener('focus', this.onFocus);
    }

    disconnectedCallback() {
        window.removeEventListener('focus', this.onFocus);
    }

    /** Coming back from a test login: reload the cards so they can ask "Did you land inside?". */
    async checkForNewLogins() {
        if (!this.canManage || Date.now() - this.lastLinkCheck < 5000) {
            return;
        }
        this.lastLinkCheck = Date.now();
        try {
            await refreshApex(this.wiredCardsResult);
        } catch (e) {
            // The next reload will show it.
        }
    }

    failedIds = [];
    isDownloading = false;

    async handleConfirmYes(event) {
        const cardId = event.currentTarget.dataset.id;
        try {
            await confirmLink({ cardId });
            await refreshApex(this.wiredCardsResult);
            this.toast('Ready', 'Nice. This sandbox card is Ready again.', 'success');
        } catch (error) {
            this.toast('Could not save', this.readError(error), 'error');
        }
    }

    handleConfirmNo(event) {
        this.failedIds = [...this.failedIds, event.currentTarget.dataset.id];
    }

    /** Saves production's SAML metadata as a file for "New from Metadata File" in the sandbox. */
    async handleDownloadMetadata() {
        this.isDownloading = true;
        try {
            const xml = await getIdpMetadata();
            const link = document.createElement('a');
            link.href = 'data:application/xml;charset=utf-8,' + encodeURIComponent(xml);
            link.download = 'production-saml-metadata.xml';
            link.click();
            this.toast('Downloaded', 'production-saml-metadata.xml is in your Downloads folder. Upload it in the sandbox with New from Metadata File.', 'success');
        } catch (error) {
            this.toast('Could not download the SAML file', this.readError(error), 'error');
        } finally {
            this.isDownloading = false;
        }
    }

    @wire(getCertStatus)
    wiredCert({ data }) {
        this.certStatus = data || undefined;
    }

    /** Banner for admins when production's login certificate expires within 60 days. */
    get certBanner() {
        const c = this.certStatus;
        if (!c || c.level === 'OK') {
            return null;
        }
        const expired = c.daysLeft < 0;
        return {
            cssClass: 'slds-notify slds-notify_alert slds-m-bottom_medium ' + (c.level === 'DANGER' ? 'slds-alert_error' : 'slds-alert_warning'),
            icon: c.level === 'DANGER' ? 'utility:error' : 'utility:warning',
            text: expired
                ? `Sandbox logins stopped working: the login certificate "${c.name}" expired.`
                : `Sandbox logins stop working in ${c.daysLeft} day${c.daysLeft === 1 ? '' : 's'}, when the login certificate "${c.name}" expires.`
        };
    }

    get certExpires() {
        return this.certStatus ? this.certStatus.expires : null;
    }

    @wire(getOrgDomain)
    wiredOrgDomain({ data }) {
        if (data) {
            this.orgDomain = data;
        }
    }

    /** Production's SAML metadata. A sandbox's "New from Metadata URL" reads issuer, certificate and endpoints from it. */
    get metadataUrl() {
        return this.orgDomain ? `${this.orgDomain}/.well-known/samlidp.xml` : '';
    }

    @wire(getPublicGroups)
    wiredGroups({ data }) {
        if (data) {
            this.groupOptions = [{ label: 'Everyone with the app', value: '' }, ...data];
        }
    }

    /** The logo PNG is used as a stencil filled with the brand color (purple light / cream dark). */
    get logoStyle() {
        return `--esl-logo: url("${LOGO}")`;
    }

    get isLoading() {
        return this.rawCards === undefined;
    }

    get isEmpty() {
        return Array.isArray(this.rawCards) && this.rawCards.length === 0 && !this.errorMessage;
    }

    // Add display-only properties (CSS classes, hint text) to each card.
    get cards() {
        return (this.rawCards || []).map((card) => {
            const ready = card.status === 'READY';
            return {
                ...card,
                sandboxLabel: card.sandboxName || '—',
                refreshDisabled: card.status === 'REFRESHING' || !card.sandboxName,
                confirmingRefresh: this.confirmingId === card.id,
                confirmLabel: `Type ${card.sandboxName} to confirm`,
                refreshNowDisabled: this.isRefreshing
                    || (this.confirmText || '').trim().toLowerCase() !== (card.sandboxName || '').toLowerCase(),
                loginDisabled: !ready,
                hint: HINTS[card.status],
                badgeClass: BADGES[card.status],
                cardClass: 'slds-box slds-theme_default sandbox-card' + (ready ? ' sandbox-card_ready' : ' sandbox-card_inactive'),
                bodyClass: ready ? '' : 'greyed-out',
                groupValue: card.visibleToGroup || '',
                // A card whose login link is production's /idp/login?app=... already has its login app.
                showCreateApp: this.canManage && !(card.loginUrl || '').includes('/idp/login?app='),
                // External Client App links (app=1O0...): admins can re-run the access grant any time.
                showFixAccess: this.canManage && card.needsAccessFix === true,
                showNextSteps: this.canManage && !ready && card.status !== 'REFRESHING' && card.status !== 'NEEDS_ACTIVATION',
                showActivateLink: this.canManage && card.status === 'NEEDS_ACTIVATION',
                showRefreshNote: this.canManage && card.status === 'REFRESHING',
                needsCert: card.status === 'NEEDS_CERT',
                needsSandboxSide: card.status === 'NOT_SET_UP' || card.status === 'NEEDS_RELINK',
                creatingApp: this.creatingAppId === card.id,
                createAppDisabled: !!this.creatingAppId,
                relinkOpen: this.relinkOpenId === card.id,
                relinkToggleLabel: this.relinkOpenId === card.id ? 'Hide steps' : 'Show me how',
                askConfirm: this.canManage && !!card.loginSentAt && !this.failedIds.includes(card.id),
                showFailedHint: this.failedIds.includes(card.id),
                remoteSiteUrl: card.sandboxUrl ? `${card.sandboxUrl.replace(/\/+$/, '')}/lightning/setup/SecurityRemoteProxy/home` : null,
                ssoSetupUrl: card.sandboxUrl ? `${card.sandboxUrl.replace(/\/+$/, '')}/lightning/setup/SingleSignOn/home` : null,
                entityId: card.sandboxUrl ? card.sandboxUrl.replace(/\/+$/, '') : 'the sandbox\'s own URL'
            };
        });
    }

    handleLogin(event) {
        const url = event.currentTarget.dataset.url;
        if (url) {
            window.open(url, '_blank', 'noopener');
        }
    }

    async handleGroupChange(event) {
        const cardId = event.target.dataset.id;
        const groupDevName = event.detail.value;
        try {
            await setCardGroup({ cardId, groupDevName });
            await refreshApex(this.wiredCardsResult);
            const picked = this.groupOptions.find((o) => o.value === groupDevName);
            this.toast('Saved', `This card is now visible to: ${picked ? picked.label : groupDevName}.`, 'success');
        } catch (error) {
            await refreshApex(this.wiredCardsResult);
            this.toast('Could not change who sees this card', this.readError(error), 'error');
        }
    }

    async handleCreateApp(event) {
        const cardId = event.currentTarget.dataset.id;
        this.creatingAppId = cardId;
        try {
            let deployId = await startLoginApp({ cardId });
            let grantChecks = 0;
            // Salesforce builds the app in the background; check every few seconds for up to 4 minutes.
            for (let i = 0; i < 40; i++) {
                // eslint-disable-next-line @lwc/lwc/no-async-operation
                await new Promise((resolve) => setTimeout(resolve, deployId ? 8000 : 4000));
                const result = await finishLoginApp({ cardId, deployId });
                if (result.granting) {
                    // The app is built and linked; only the permission-set access is still being added.
                    deployId = '';
                    grantChecks++;
                    if (grantChecks >= 10) {
                        await refreshApex(this.wiredCardsResult);
                        this.toast('Login app linked: one more step', result.manualAccessSteps, 'warning');
                        return;
                    }
                    continue;
                }
                if (result.done) {
                    await refreshApex(this.wiredCardsResult);
                    this.toast(result.success ? 'Login app created' : 'Login app: one more step',
                        result.message, result.success ? 'success' : 'warning');
                    return;
                }
            }
            this.toast('Still working', 'Salesforce is taking a while. Click "Step 1: Create a Login App" again in a few minutes; it picks up where it left off.', 'warning');
        } catch (error) {
            this.toast('Could not create the login app', this.readError(error), 'error');
        } finally {
            this.creatingAppId = undefined;
        }
    }

    handleToggleRelink(event) {
        const id = event.currentTarget.dataset.id;
        this.relinkOpenId = this.relinkOpenId === id ? undefined : id;
    }

    async handleCopy(event) {
        const text = event.currentTarget.dataset.text;
        try {
            await navigator.clipboard.writeText(text);
            this.toast('Copied', text, 'success');
        } catch (e) {
            this.toast('Copy it by hand', `Select and copy: ${text}`, 'info');
        }
    }

    handleAskRefresh(event) {
        this.confirmingId = event.currentTarget.dataset.id;
        this.confirmText = '';
    }

    handleConfirmText(event) {
        this.confirmText = event.target.value;
    }

    handleCancelRefresh() {
        this.confirmingId = undefined;
        this.confirmText = '';
    }

    async handleRefreshNow(event) {
        const cardId = event.currentTarget.dataset.id;
        this.isRefreshing = true;
        try {
            await refreshSandbox({ cardId, typedName: this.confirmText });
            this.confirmingId = undefined;
            this.confirmText = '';
            await refreshApex(this.wiredCardsResult);
            this.toast('Refresh started', 'Salesforce is refreshing the sandbox. This can take from minutes to days; the card updates when it finishes.', 'success');
        } catch (error) {
            this.toast('Refresh not started', this.readError(error), 'error');
        } finally {
            this.isRefreshing = false;
        }
    }

    async handleSync() {
        this.isChecking = true;
        try {
            const message = await syncSandboxes();
            await refreshApex(this.wiredCardsResult);
            this.toast('Sync done', message, 'success');
        } catch (error) {
            this.toast('Sync failed', this.readError(error), 'error');
        } finally {
            this.isChecking = false;
        }
    }

    handleReload() {
        return refreshApex(this.wiredCardsResult);
    }

    async runAndReload(apexMethod, cardId, successMessage) {
        try {
            await apexMethod({ cardId });
            await refreshApex(this.wiredCardsResult);
            this.toast('Saved', successMessage, 'success');
        } catch (error) {
            this.toast('Could not save', this.readError(error), 'error');
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    readError(error) {
        if (error?.body?.message) {
            return error.body.message;
        }
        return error?.message || 'Unknown error';
    }
}