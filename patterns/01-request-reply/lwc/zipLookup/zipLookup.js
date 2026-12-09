import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import lookup from '@salesforce/apex/ZipLookupController.lookup';
import applyToAccount from '@salesforce/apex/ZipLookupController.applyToAccount';

export default class ZipLookup extends LightningElement {
    @api recordId;
    countryCode = 'US';
    postalCode = '';
    result;
    error;
    loading = false;

    get places() {
        return (this.result?.places || []).map((p, i) => ({ ...p, key: String(i) }));
    }

    get notFound() {
        return this.result && !this.result.found;
    }

    handleCountry(e) {
        this.countryCode = e.target.value;
    }

    handlePostal(e) {
        this.postalCode = e.target.value;
    }

    // Request and Reply: the user waits for the external answer.
    async handleLookup() {
        this.loading = true;
        this.error = undefined;
        this.result = undefined;
        try {
            this.result = await lookup({ countryCode: this.countryCode, postalCode: this.postalCode });
        } catch (e) {
            this.error = e?.body?.message || 'Lookup failed';
        } finally {
            this.loading = false;
        }
    }

    async handleApply(e) {
        const place = this.places[Number(e.target.dataset.index)];
        try {
            await applyToAccount({
                accountId: this.recordId,
                city: place.city,
                state: place.state,
                country: this.result.country,
                postalCode: this.result.postalCode
            });
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.dispatchEvent(
                new ShowToastEvent({ title: 'Billing address updated', variant: 'success' })
            );
        } catch (err) {
            this.error = err?.body?.message || 'Update failed';
        }
    }
}
