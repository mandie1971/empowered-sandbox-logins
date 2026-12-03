# Empowered Sandbox Logins

A Salesforce app for **production** that gives people one-click logins into their sandboxes.
Production is the SAML identity provider. Each sandbox gets a card with a **Log in** button.
The card greys out when the sandbox can't be logged into (refreshed, not set up yet, or holding an old
certificate) and shows admins the exact next steps.

Free and open source under the [MIT License](LICENSE). Install it as an unlocked package (link below) or deploy the source.

## What it does

- **Logins tab:** one card per sandbox. Status: Ready / Not set up / Needs re-link / Needs new certificate / Refresh in progress.
- **Nightly sync (2 AM) + "Sync sandboxes" button:** reads production's sandbox list and refresh history.
  Creates cards for new sandboxes, records refresh dates (which greys the card out), hides cards for deleted sandboxes,
  and checks production's login certificate.
- **Next steps on greyed-out cards (admins):** numbered steps for that card's situation: a **Download production's SAML file**
  button, the "do these in the sandbox" steps (Single Sign-On Settings > **New from Metadata File**) with a link straight to the
  sandbox's Single Sign-On Settings, and links to the optional script.
- **Step 1: Create a Login App (admins):** creates the sandbox's SAML External Client App in production, gives the
  Empowered Sandbox Logins permission sets access to it and puts its IdP-Initiated Login URL on the card.
  (Salesforce no longer allows new connected apps; existing ones keep working.)
- **Fix login app access (admins):** shows only when a card's login app is missing permission-set access; one click fixes it.
- **Test log in + confirm:** greyed-out cards give admins **Test log in**. When production's log shows it sent a login to that
  sandbox, the card asks "Did you land inside?"; **Yes, I'm in** makes it Ready, **No, I got an error** keeps the steps open.
  (Production only knows it *sent* the login; the sandbox can still reject it with an "SSO error" if its side isn't set up.)
- **Refresh sandbox (admins):** starts a refresh from the card after typing the sandbox name.
- **Certificate watch:** records which certificate production's Identity Provider signs with and when it expires
  (custom setting `Sandbox_Login_Settings__c`). Admins see a banner 60 days before (red at 14); the Admin permission set
  gets an email at 30 and 7 days; cards linked before a certificate switch show **Needs new certificate**.
- **Visible to (admins):** limit a card to one public group, on the Logins page or the card's record page.
- **Setup Guide tab:** a live checklist for the one-time setup, plus all the how-tos.

## When a card is grey

| Situation | Card |
|---|---|
| No IdP Login URL yet | "Not set up" |
| Never linked, or refreshed after it was last linked | "Needs re-link" |
| Linked before production switched certificates | "Needs new certificate" |
| A refresh is running | "Refresh in progress" |
| Otherwise | "Ready" |

"Linked" means an admin confirmed a test login after the last refresh (or the optional script set the sandbox up and stamped it).

## What's in the package (`force-app`)

| Folder / file | What it is |
|---|---|
| `applications`, `tabs`, `flexipages` | The Empowered Sandbox Logins app, its tabs, the Logins and Setup Guide pages, and the Sandbox Card record page (Dynamic Forms) |
| `objects/Sandbox_Card__c`, `layouts` | One record per sandbox. Private sharing; `Visible_To_Group__c` and the "Visible to Group" sharing reason control who sees each card |
| `objects/Sandbox_Login_Settings__c` | Custom setting: production's current login certificate and which reminder emails went out |
| `classes/SandboxLoginController` | Backs the Logins page (cards, statuses, buttons, Visible to, certificate banner) |
| `classes/SandboxRefreshChecker` + `SandboxRefreshSchedule` | The sync (Tooling API, through the Named Credential) and its nightly schedule |
| `classes/SandboxLoginSetup` | The Setup Guide's Connect button: creates the External/Named Credential and turns on the nightly sync |
| `classes/SandboxLoginAppBuilder` | Create a Login App / Fix login app access (Metadata REST API through the Named Credential) |
| `classes/SandboxAutoLink` | Reads production's Identity Provider event log so a card can ask "Did you land inside?" after a test login |
| `classes/SandboxCertWatch` | Certificate check, banner data and reminder emails |
| `classes/SandboxCardSharing` + `triggers/SandboxCardTrigger` | Writes each card's sharing from its Visible to Group value |
| `lwc/sandboxLoginCards`, `lwc/sandboxLoginSetupGuide`, `lwc/sandboxCardVisibility` | The Logins page, the Setup Guide, the record page's "Visible to" box |
| `permissionsets/Sandbox_Logins_Admin`, `Sandbox_Logins_User` | Admins: everything, sees every card. Users: the Logins tab and the cards shared with them |
| `staticresources/Sandbox_Login_Link_Script` | The optional script, downloadable from the Setup Guide and cards |
| `*Test` classes | Apex tests |

Not in the package: `scripts/` (the same script ships inside the package as a static resource).
The "Sandbox Logins Refresh Check" External Client App isn't in the package either: each org creates it once (3 steps, shown on the Setup Guide), because a local app with client credentials can't be packaged.

## Install

One-time, in **production**.

**Install version 1.0.1:**
- Production: https://login.salesforce.com/packaging/installPackage.apexp?p0=04tfj000000pextAAA
- Sandbox (to try it first): https://test.salesforce.com/packaging/installPackage.apexp?p0=04tfj000000pextAAA

Or with the CLI: `sf package install --package 04tfj000000pextAAA --security-type AdminsOnly --target-org <alias> --wait 20`


1. Install the package (or deploy `force-app`) into **production**. Choose **Install for Admins Only**.
2. **Assign Empowered Sandbox Logins - Admin to yourself, then open the Setup Guide tab.**
3. The Setup Guide's **One-time setup for this org** box lists everything else and checks itself each time you open it:
   the Admin and User permission sets, the Identity Provider (on, with a certificate that isn't expired) and the
   Sandbox Logins Refresh Check key and secret. Each row that isn't done shows its steps.
4. Once the key and secret are saved, sandboxes get a card every night on their own. Follow each grey card's **Next steps**.
5. *Optional:* if admins prefer **New from Metadata URL** in sandboxes over uploading the SAML file, add a Remote Site Setting
   here (Setup > **Remote Site Settings** > New: Name `Production_Login`, URL = your My Domain). Sandboxes refreshed or created
   afterwards inherit it.
6. **Record page:** deploying from source sets the Sandbox Card record page as the org default for desktop.
   Not yet checked for a package install. If a Sandbox Card opens on the standard page: gear > **Edit Page** >
   **Activation** > **Org Default**.

The per-sandbox login apps (`Sandbox_Login` and `Sandbox_Login_<sandbox>`) are hidden from the App Launcher automatically,
after **Create a Login App** and by the nightly sync. Everyone logs in from the cards.

**Orgs that already have an External Client App named "Sandbox Logins Refresh Check"** keep it: the package doesn't contain one.

### Deploying from source

```bash
# Test in a sandbox first
sf project deploy start --source-dir force-app --target-org <sandbox alias> \
  --test-level RunSpecifiedTests --tests SandboxLoginControllerTest --tests SandboxRefreshCheckerTest \
  --tests SandboxLoginSetupTest --tests SandboxCardSharingTest --tests SandboxLoginAppBuilderTest \
  --tests SandboxCertWatchTest --tests SandboxAutoLinkTest --tests SandboxLoginAppHiderTest

# Production: validate first (nothing is saved), then quick-deploy the validation ID
sf project deploy validate --source-dir force-app --target-org <prod alias> --test-level RunSpecifiedTests ...
sf project deploy quick --job-id <validation ID> --target-org <prod alias>
```

- Deploying `SandboxRefreshChecker` while the nightly job is scheduled needs Setup > **Deployment Settings** >
  "Allow deployments of components when corresponding Apex jobs are pending or in progress".
- After the first install, or if sharing ever looks wrong, run this once in production
  (VS Code > command palette > **SFDX: Execute Anonymous Apex with Editor Contents**):

```apex
SandboxCardSharing.recalculateAll();
```

- The **Admin** permission set's access to the External Credential is added at runtime (Connect, or **Run a test sync**),
  not stored in the permission set file. Deploying the permission set from source removes it; click **Run a test sync** afterwards to put it back.

## After a refresh (what an admin does)

1. The card greys out on its own.
2. Follow the card's **Next steps** (about 2 minutes in the sandbox), or run the script with `--sandbox-only`.
3. Click **Test log in**. When you come back to the page, answer **Yes, I'm in** and the card is Ready.

Nothing changes in production after a refresh: the card's IdP-Initiated Login URL and the login app
(ACS = the sandbox's plain URL) stay the same.

If a login lands on the sandbox's normal login page or says you're not authorized: click **Fix login app access** on the card
(or give the permission sets access by hand: Setup > Permission Sets > each one > External Client App Access), and check that
**SAML Enabled** is on in the sandbox's Single Sign-On Settings.

## Advanced (optional): one command per sandbox

`scripts/link-sandbox.sh` does the sandbox steps (and the production checks) with the `sf` CLI.
It's also in the package as `Sandbox_Login_Link_Script`, downloadable from the Setup Guide and the cards.

```bash
sf org login web --alias prod
sf org login web --alias mysandbox --instance-url https://<domain>--<sandbox>.sandbox.my.salesforce.com
bash scripts/link-sandbox.sh --prod prod --sandbox mysandbox --dry-run        # checks, changes nothing
bash scripts/link-sandbox.sh --prod prod --sandbox mysandbox                  # shows the plan, asks for y
bash scripts/link-sandbox.sh --prod prod --sandbox mysandbox --sandbox-only   # after a refresh
```

- **Sandbox:** adds the Remote Site Setting for production, creates or updates the SAML setting (issuer, current certificate from
  `/.well-known/samlidp.xml`, Entity ID, User ID in Subject, RSA-SHA256) and turns on SAML. Re-running updates; it never duplicates.
- **Production:** finds the sandbox's login app (SAML External Client App, or an older connected app) and reports wrong settings;
  if there's none, it creates an External Client App. It gives the permission sets access, sets the card's IdP Login URL and stamps Last Linked.
- It never deletes anything. macOS/Linux, or Windows via Git Bash or WSL. Needs only `sf`, `curl`, `sed`, `grep`.
- If you edit `scripts/link-sandbox.sh`, copy it over `force-app/main/default/staticresources/Sandbox_Login_Link_Script.resource` too.

## Building a new package version (maintainers)

Unlocked package, no namespace. Only `force-app` is packaged.

```bash
sf package version create --package "Empowered Sandbox Logins" --installation-key-bypass --code-coverage --wait 30 --target-dev-hub <devhub>
sf package version promote --package "Empowered Sandbox Logins@<version>" --target-dev-hub <devhub>
```

## Good to know

- Cards match sandboxes by **Sandbox Name** (or the card title if Sandbox Name is blank). Uncheck **Active** to hide one.
- Salesforce ignores `WHERE Status = ...` on SandboxProcess, so the code fetches all rows and checks Status itself.
- Use production's IdP-Initiated Login URL on cards. The sync only touches cards that still hold a sandbox `?so=` link
  (it swaps in the new org ID after a refresh); `/idp/login?app=` links are never changed.
- Refresh intervals still apply (Developer 1 day, Partial 5, Full 29).

## License

[MIT](LICENSE). Free to use, change and share.
