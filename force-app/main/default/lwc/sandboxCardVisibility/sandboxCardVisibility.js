import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import canManage from '@salesforce/apex/SandboxLoginController.canManage';
import getPublicGroups from '@salesforce/apex/SandboxLoginController.getPublicGroups';
import setCardGroup from '@salesforce/apex/SandboxLoginController.setCardGroup';
import GROUP_FIELD from '@salesforce/schema/Sandbox_Card__c.Visible_To_Group__c';

const EVERYONE = { label: 'Everyone with the app', value: '' };

/** "Visible to" dropdown for the Sandbox Card record page. Saves through the same Apex as the Logins page. */
export default class SandboxCardVisibility extends LightningElement {
    @api recordId;
    canManage = false;
    options = [EVERYONE];
    isSaving = false;
    record;

    @wire(getRecord, { recordId: '$recordId', fields: [GROUP_FIELD] })
    wiredRecord({ data }) {
        if (data) {
            this.record = data;
        }
    }

    @wire(canManage)
    wiredCanManage({ data }) {
        this.canManage = data === true;
    }

    @wire(getPublicGroups)
    wiredGroups({ data }) {
        if (data) {
            this.options = [EVERYONE, ...data];
        }
    }

    get value() {
        return (this.record && getFieldValue(this.record, GROUP_FIELD)) || '';
    }

    async handleChange(event) {
        const groupDevName = event.detail.value;
        this.isSaving = true;
        try {
            await setCardGroup({ cardId: this.recordId, groupDevName });
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            const picked = this.options.find((o) => o.value === groupDevName);
            this.toast('Saved', `This card is now visible to: ${picked ? picked.label : groupDevName}.`, 'success');
        } catch (error) {
            this.toast('Could not change who sees this card', error?.body?.message || error?.message || 'Unknown error', 'error');
        } finally {
            this.isSaving = false;
        }
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
