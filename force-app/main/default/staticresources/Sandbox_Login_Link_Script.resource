#!/usr/bin/env bash
#
# Empowered Sandbox Logins: link (or re-link) one sandbox for single sign-on from production.
#
# OPTIONAL. The step-by-step Setup Guide does the same thing by hand. Use this if you're
# comfortable with the Salesforce CLI (sf). Works on macOS/Linux, and on Windows in Git Bash or WSL.
#
# Usage:
#   ./link-sandbox.sh --prod <prod alias> --sandbox <sandbox alias> [--name <sandbox name>] [--dry-run] [--sandbox-only]
#
# Before you run it:
#   sf org login web --alias <prod alias>
#   sf org login web --alias <sandbox alias> --instance-url https://<domain>--<sandbox>.sandbox.my.salesforce.com
#
# What it does (it shows you everything first and asks you to type y):
#   Sandbox:    adds a Remote Site Setting for production, creates or updates the "Production" SAML setting (issuer, current certificate, Entity ID,
#               User ID in the Subject, RSA-SHA256) and turns on SAML. Safe to re-run: it updates, never duplicates.
#   Production: checks the sandbox's login app (a SAML External Client App, or an older connected app),
#               creates an External Client App if there is none, approves the Empowered Sandbox Logins permission sets on it,
#               puts its login link on the sandbox's card, and marks the card Ready.
#   It never deletes anything.
#
# --dry-run checks everything (Salesforce validates the deploys) and changes nothing.
# --sandbox-only changes only the sandbox (production is read, never changed).

set -euo pipefail

PROD=""; SANDBOX=""; NAME=""; DRY_RUN=false; SANDBOX_ONLY=false
ADMIN_PS="Sandbox_Logins_Admin"; USER_PS="Sandbox_Logins_User"; TEST_CLASS="SandboxCardSharingTest"

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
die()  { printf '\nSTOPPED: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --prod) PROD="${2:-}"; shift 2 ;;
        --sandbox) SANDBOX="${2:-}"; shift 2 ;;
        --name) NAME="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=true; shift ;;
        --sandbox-only) SANDBOX_ONLY=true; shift ;;
        -h|--help) usage ;;
        *) say "Unknown option: $1"; usage ;;
    esac
done
[ -n "$PROD" ] && [ -n "$SANDBOX" ] || usage
command -v sf >/dev/null || die "The Salesforce CLI (sf) isn't installed."
command -v curl >/dev/null || die "curl isn't installed."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# ---------- helpers (plain sed/grep, no jq needed) ----------

# Value of a "key": "value" line in sf --json output.
json_value() { sed -n "s/.*\"$1\": *\"\([^\"]*\)\".*/\1/p" | head -n 1; }

# First data row of a CSV query result (no header), or nothing.
query_csv() {
    local org="$1" soql="$2" tooling="${3:-}"
    if [ "$tooling" = "tooling" ]; then
        sf data query -o "$org" -q "$soql" -r csv --use-tooling-api 2>/dev/null | tail -n +2 | tr -d '\r'
    else
        sf data query -o "$org" -q "$soql" -r csv 2>/dev/null | tail -n +2 | tr -d '\r'
    fi
}

org_url() {
    local url
    url="$(sf org display -o "$1" --json 2>/dev/null | json_value instanceUrl)"
    [ -n "$url" ] || die "Can't read org \"$1\". Log in first: sf org login web --alias $1"
    url="${url%/}"
    printf '%s' "$url"
}

new_project() {
    mkdir -p "$1/force-app"
    printf '{"packageDirectories":[{"path":"force-app","default":true}],"sourceApiVersion":"64.0"}' > "$1/sfdx-project.json"
}

# Deploy quietly. $1 = project folder, rest = sf args. Shows the errors if it fails.
deploy() {
    local dir="$1"; shift
    if ( cd "$dir" && sf project deploy start -d force-app -w 15 "$@" ) > "$WORK/deploy.log" 2>&1; then
        return 0
    fi
    grep -E "^Error|│" "$WORK/deploy.log" | grep -v "Line:Column" | sed 's/^/    /' | head -n 12
    return 1
}

# Contents of <tag> in a file (first match, one line).
xml_value() { tr -d '\n\r' < "$2" | sed -n "s:.*<$1>\([^<]*\)</$1>.*:\1:p"; }

# ---------- 1. Read both orgs (read-only) ----------

step "Reading your orgs"
PROD_URL="$(org_url "$PROD")"
SB_URL="$(org_url "$SANDBOX")"
case "$PROD_URL" in *.sandbox.my.salesforce.com) die "--prod \"$PROD\" is a sandbox ($PROD_URL)." ;; esac
case "$SB_URL" in *.sandbox.my.salesforce.com) ;; *) die "--sandbox \"$SANDBOX\" doesn't look like a sandbox My Domain URL ($SB_URL)." ;; esac
if [ -z "$NAME" ]; then
    NAME="$(printf '%s' "$SB_URL" | sed -n 's#^https://[^/]*--\([^.]*\)\.sandbox\.my\.salesforce\.com$#\1#p')"
    [ -n "$NAME" ] || die "Couldn't work out the sandbox name from $SB_URL. Pass --name."
fi
SAFE_NAME="$(printf '%s' "$NAME" | sed 's/[^A-Za-z0-9]/_/g')"
say "Production: $PROD_URL"
say "Sandbox:    $SB_URL  (name: $NAME)"

# Production's identity provider certificate, from its public SAML metadata.
CERT="$(curl -fsS "$PROD_URL/.well-known/samlidp.xml" | tr -d '\n\r' | sed -n 's#.*<ds:X509Certificate>\([^<]*\)</ds:X509Certificate>.*#\1#p')" \
    || die "Couldn't read $PROD_URL/.well-known/samlidp.xml. Is the Identity Provider enabled in production (Setup > Identity Provider)?"
[ -n "$CERT" ] || die "No certificate in $PROD_URL/.well-known/samlidp.xml. Enable the Identity Provider in production first."

# ---------- 2. Sandbox: what's there now ----------

step "Checking the sandbox"
SBP="$WORK/sandbox"; new_project "$SBP"
( cd "$SBP" && sf project retrieve start -o "$SANDBOX" -m SamlSsoConfig -m "Settings:Security" >/dev/null 2>&1 ) || true
SAML_NAME="Production"
EXISTING=""
for f in "$SBP"/force-app/main/default/samlssoconfigs/*.samlssoconfig-meta.xml; do
    [ -f "$f" ] || continue
    if [ "$(xml_value issuer "$f")" = "$PROD_URL" ]; then
        EXISTING="$f"
        SAML_NAME="$(basename "$f" .samlssoconfig-meta.xml)"
        break
    fi
done
if [ -n "$EXISTING" ]; then
    say "Found SAML setting \"$SAML_NAME\" for production. It will be updated."
else
    say "No SAML setting for production yet. \"Production\" will be created."
fi
# Salesforce requires a request-signing certificate on the SAML setting (not the default one).
# Keep the one already set; otherwise use the sandbox's newest certificate that hasn't expired.
SIGN_CERT=""
[ -n "$EXISTING" ] && SIGN_CERT="$(xml_value requestSigningCertId "$EXISTING")"
if [ -z "$SIGN_CERT" ]; then
    SIGN_CERT="$(query_csv "$SANDBOX" "SELECT Id FROM Certificate WHERE ExpirationDate > TODAY ORDER BY ExpirationDate DESC LIMIT 1" tooling | cut -d, -f1)"
    SIGN_CERT="${SIGN_CERT:0:15}"
fi
[ -n "$SIGN_CERT" ] || die "The sandbox has no unexpired certificate to sign SAML requests with. Create one: Setup > Certificate and Key Management > Create Self-Signed Certificate. Then run this again."
SEC="$SBP/force-app/main/default/settings/Security.settings-meta.xml"
[ -f "$SEC" ] || die "Couldn't read the sandbox's Security settings. Is \"$SANDBOX\" logged in as an admin?"
SAML_ON="$(tr -d '\n\r' < "$SEC" | sed -n 's:.*<enableSamlLogin>\([a-z]*\)</enableSamlLogin>.*:\1:p')"
say "SAML Enabled now: ${SAML_ON:-unknown}"

# Build the sandbox deploy.
SBD="$WORK/sandbox-deploy"; new_project "$SBD"
mkdir -p "$SBD/force-app/main/default/samlssoconfigs" "$SBD/force-app/main/default/settings" "$SBD/force-app/main/default/remoteSiteSettings"
# Lets "New from Metadata URL" in the sandbox read production's SAML details (safe to deploy again).
cat > "$SBD/force-app/main/default/remoteSiteSettings/Sandbox_Logins_Production.remoteSite-meta.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<RemoteSiteSetting xmlns="http://soap.sforce.com/2006/04/metadata">
    <description>Production's My Domain, so "New from Metadata URL" can read its SAML metadata (Empowered Sandbox Logins).</description>
    <disableProtocolSecurity>false</disableProtocolSecurity>
    <isActive>true</isActive>
    <url>$PROD_URL</url>
</RemoteSiteSetting>
EOF
cat > "$SBD/force-app/main/default/samlssoconfigs/$SAML_NAME.samlssoconfig-meta.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<SamlSsoConfig xmlns="http://soap.sforce.com/2006/04/metadata">
    <identityLocation>SubjectNameId</identityLocation>
    <identityMapping>UserId</identityMapping>
    <issuer>$PROD_URL</issuer>
    <loginUrl>$PROD_URL/idp/endpoint/HttpPost</loginUrl>
    <name>$SAML_NAME</name>
    <redirectBinding>false</redirectBinding>
    <requestSignatureMethod>1</requestSignatureMethod>
    <requestSigningCertId>$SIGN_CERT</requestSigningCertId>
    <samlEntityId>$SB_URL</samlEntityId>
    <samlVersion>SAML2_0</samlVersion>
    <useConfigRequestMethod>true</useConfigRequestMethod>
    <useSameDigestAlgoForSigning>true</useSameDigestAlgoForSigning>
    <userProvisioning>false</userProvisioning>
    <validationCert>$CERT</validationCert>
</SamlSsoConfig>
EOF
# Only the single sign-on part of Security settings, with SAML turned on. Everything else is left alone.
SSO_BLOCK="$(tr -d '\r' < "$SEC" | sed -n '/<singleSignOnSettings>/,/<\/singleSignOnSettings>/p' \
    | sed 's:<enableSamlLogin>false</enableSamlLogin>:<enableSamlLogin>true</enableSamlLogin>:')"
[ -n "$SSO_BLOCK" ] || SSO_BLOCK="    <singleSignOnSettings>
        <enableSamlLogin>true</enableSamlLogin>
    </singleSignOnSettings>"
cat > "$SBD/force-app/main/default/settings/Security.settings-meta.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<SecuritySettings xmlns="http://soap.sforce.com/2006/04/metadata">
$SSO_BLOCK
</SecuritySettings>
EOF

# ---------- 3. Production: connected app, permission sets, card (read-only checks) ----------

step "Checking production"
PP="$WORK/prod"; new_project "$PP"
( cd "$PP" && sf project retrieve start -o "$PROD" -m ConnectedApp -m ExtlClntAppSamlConfigurablePolicies >/dev/null 2>&1 ) || true
APP_NAME=""; APP_FILE=""; APP_KIND=""
# Older connected apps (made before Spring '26)
for f in "$PP"/force-app/main/default/connectedApps/*.connectedApp-meta.xml; do
    [ -f "$f" ] || continue
    ent="$(xml_value entityUrl "$f")"
    if [ "${ent%/}" = "$SB_URL" ]; then
        APP_FILE="$f"; APP_NAME="$(basename "$f" .connectedApp-meta.xml)"; APP_KIND="connected app"; break
    fi
done
# External Client Apps with SAML
if [ -z "$APP_NAME" ]; then
    for f in "$PP"/force-app/main/default/extlClntAppSamlConfigurablePolicies/*.ecaSamlPlcy-meta.xml; do
        [ -f "$f" ] || continue
        ent="$(xml_value entityUrl "$f")"
        if [ "${ent%/}" = "$SB_URL" ]; then
            APP_FILE="$f"; APP_NAME="$(xml_value externalClientApplication "$f")"; APP_KIND="External Client App"; break
        fi
    done
fi

CREATE_APP=false
if [ -n "$APP_NAME" ]; then
    say "Login app for this sandbox: $APP_NAME ($APP_KIND)"
    if [ "$APP_KIND" = "connected app" ]; then SUBJ=samlSubjectType; ALGO=samlSigningAlgoType; WHERE="App Manager"
    else SUBJ=subjectType; ALGO=signingAlgorithmType; WHERE="External Client App Manager"; fi
    problems=""
    [ "$(xml_value acsUrl "$APP_FILE" | sed 's:/$::')" = "$SB_URL" ] || problems="$problems\n  - ACS URL should be $SB_URL (it's $(xml_value acsUrl "$APP_FILE"))"
    [ "$(xml_value issuer "$APP_FILE")" = "$PROD_URL" ] || problems="$problems\n  - Issuer should be $PROD_URL"
    [ "$(xml_value "$SUBJ" "$APP_FILE")" = "UserId" ] || problems="$problems\n  - Subject Type should be User ID"
    [ "$(xml_value "$ALGO" "$APP_FILE")" = "SHA256" ] || problems="$problems\n  - Signing Algorithm should be SHA256"
    if [ -n "$problems" ]; then
        printf 'Settings to fix by hand (Setup > %s > %s):%b\n' "$WHERE" "$APP_NAME" "$problems"
    else
        say "Its SAML settings look right."
    fi
else
    CREATE_APP=true
    APP_KIND="External Client App"
    APP_NAME="$(printf 'Sandbox_Login_%s' "$SAFE_NAME" | cut -c1-40)"
    say "No login app for this sandbox yet. Will create External Client App \"$APP_NAME\"."
    new_project "$PP/deploy"
    D="$PP/deploy/force-app/main/default"
    mkdir -p "$D/externalClientApps" "$D/extlClntAppPolicies" "$D/extlClntAppSamlConfigurablePolicies"
    cat > "$D/externalClientApps/$APP_NAME.eca-meta.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<ExternalClientApplication xmlns="http://soap.sforce.com/2006/04/metadata">
    <contactEmail>noreply@example.com</contactEmail>
    <description>SAML single sign-on from production into $SB_URL. Created by Empowered Sandbox Logins.</description>
    <distributionState>Local</distributionState>
    <isProtected>false</isProtected>
    <label>Sandbox Login - $NAME</label>
</ExternalClientApplication>
XML
    cat > "$D/extlClntAppPolicies/${APP_NAME}_plcy.ecaPlcy-meta.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<ExtlClntAppConfigurablePolicies xmlns="http://soap.sforce.com/2006/04/metadata">
    <externalClientApplication>$APP_NAME</externalClientApplication>
    <isEnabled>true</isEnabled>
    <isSamlPluginEnabled>true</isSamlPluginEnabled>
    <label>${APP_NAME}_plcy</label>
</ExtlClntAppConfigurablePolicies>
XML
    cat > "$D/extlClntAppSamlConfigurablePolicies/${APP_NAME}_samlPlcy.ecaSamlPlcy-meta.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<ExtlClntAppSamlConfigurablePolicies xmlns="http://soap.sforce.com/2006/04/metadata">
    <acsUrl>$SB_URL</acsUrl>
    <encryptionType>AES_128</encryptionType>
    <entityUrl>$SB_URL</entityUrl>
    <externalClientApplication>$APP_NAME</externalClientApplication>
    <issuer>$PROD_URL</issuer>
    <label>${APP_NAME}_samlPlcy</label>
    <nameIdFormat>Unspecified</nameIdFormat>
    <signingAlgorithmType>SHA256</signingAlgorithmType>
    <subjectType>UserId</subjectType>
</ExtlClntAppSamlConfigurablePolicies>
XML
fi

CARD_ID="$(query_csv "$PROD" "SELECT Id FROM Sandbox_Card__c WHERE Sandbox_Name__c = '$NAME' OR Name = '$NAME' ORDER BY CreatedDate LIMIT 1" | cut -d, -f1)"
if [ -n "$CARD_ID" ]; then
    say "Sandbox card: $CARD_ID"
else
    say "No Sandbox Card for \"$NAME\" yet. Click Sync sandboxes on the Logins tab first, then run this again (or the card step is skipped)."
fi

# ---------- 4. Show the plan and ask ----------

step "Plan"
say "In the sandbox ($SB_URL):"
say "  - Add/update Remote Site Setting \"Sandbox_Logins_Production\" for $PROD_URL."
say "  - $( [ -n "$EXISTING" ] && echo "Update" || echo "Create" ) SAML setting \"$SAML_NAME\": issuer $PROD_URL, Entity ID $SB_URL,"
say "    User ID in the Subject, RSA-SHA256, production's current certificate."
[ "$SAML_ON" = "true" ] || say "  - Turn on SAML Enabled (Single Sign-On Settings)."
if $SANDBOX_ONLY; then
    say "In production: nothing (--sandbox-only)."
else
say "In production ($PROD_URL):"
$CREATE_APP && say "  - Create External Client App \"$APP_NAME\" with SAML (Entity ID and ACS URL $SB_URL, Subject User ID, SHA256)."
say "  - Pre-authorize permission sets $ADMIN_PS and $USER_PS on \"$APP_NAME\" (if not already)."
[ -n "$CARD_ID" ] && say "  - Set the card's IdP Login URL to the app's IdP-Initiated Login URL and mark it Ready (Last Linked = now)."
fi
say "Nothing is deleted."

if $DRY_RUN; then
    step "Dry run: asking Salesforce to validate, without saving"
    if deploy "$SBD" -o "$SANDBOX" --dry-run --test-level NoTestRun; then
        say "Sandbox changes: valid."
    else
        say "Sandbox changes: NOT valid (see above)."
    fi
    if $CREATE_APP && ! $SANDBOX_ONLY; then
        if deploy "$PP/deploy" -o "$PROD" --dry-run --test-level RunSpecifiedTests --tests "$TEST_CLASS"; then
            say "Login app: valid."
        else
            say "Login app: NOT valid (see above). Create it with Step 1: Create a Login App on the card,"
            say "or by hand (Setup Guide > Add a new sandbox)."
        fi
    fi
    say ""
    say "Dry run only. Nothing was changed."
    exit 0
fi

printf '\nType y to make these changes, anything else to stop: '
read -r answer
[ "$answer" = "y" ] || [ "$answer" = "Y" ] || { say "Stopped. Nothing was changed."; exit 0; }

# ---------- 5. Apply ----------

step "Sandbox: saving the SAML setting"
deploy "$SBD" -o "$SANDBOX" --test-level NoTestRun || die "The sandbox deploy failed (see above). Nothing in production was changed."
say "Saved."

if $SANDBOX_ONLY; then
    step "Done (sandbox only)"
    say "Production wasn't changed. If its side is already set up, click Log in on the $NAME card to test."
    exit 0
fi

if $CREATE_APP; then
    step "Production: creating External Client App $APP_NAME"
    if ! deploy "$PP/deploy" -o "$PROD" --test-level RunSpecifiedTests --tests "$TEST_CLASS"; then
        say ""
        say "Salesforce didn't create the login app (see above). The sandbox side is done."
        say "Create the production side with Step 1: Create a Login App on the card, or by hand"
        say "(Setup Guide > Add a new sandbox), then run this script again: it finds the app and finishes the rest."
        exit 1
    fi
fi

step "Production: pre-authorizing permission sets on $APP_NAME"
# Older connected apps and External Client Apps live in different places.
if [ "$APP_KIND" = "connected app" ]; then
    APP_ID="$(query_csv "$PROD" "SELECT Id FROM ConnectedApplication WHERE DeveloperName = '$APP_NAME'" tooling | cut -d, -f1)"
else
    APP_ID="$(query_csv "$PROD" "SELECT Id FROM ExternalClientApplication WHERE DeveloperName = '$APP_NAME'" tooling | cut -d, -f1)"
fi
[ -n "$APP_ID" ] || die "Couldn't find login app $APP_NAME in production's app list. Approve the permission sets and copy its IdP-Initiated Login URL by hand (Setup > External Client App Manager > $APP_NAME)."
for ps in "$ADMIN_PS" "$USER_PS"; do
    PS_ID="$(query_csv "$PROD" "SELECT Id FROM PermissionSet WHERE Name = '$ps'" | cut -d, -f1)"
    if [ -z "$PS_ID" ]; then say "  - Permission set $ps not found; skipped."; continue; fi
    HAS="$(query_csv "$PROD" "SELECT Id FROM SetupEntityAccess WHERE ParentId = '$PS_ID' AND SetupEntityId = '$APP_ID'" | cut -d, -f1)"
    if [ -n "$HAS" ]; then
        say "  - $ps: already allowed."
    else
        sf data create record -o "$PROD" -s SetupEntityAccess -v "ParentId=$PS_ID SetupEntityId=$APP_ID" >/dev/null \
            && say "  - $ps: allowed." || say "  - $ps: couldn't add it. Approve it by hand on $APP_NAME (External Client App Manager > Policies, or App Manager > Manage for connected apps)."
    fi
done
ADMIN_ONLY="true"
[ "$APP_KIND" = "connected app" ] && ADMIN_ONLY="$(query_csv "$PROD" "SELECT OptionsAllowAdminApprovedUsersOnly FROM ConnectedApplication WHERE Id = '$APP_ID'" | cut -d, -f1)"
if [ "$ADMIN_ONLY" != "true" ]; then
    say "  Note: \"$APP_NAME\" may let any user self-authorize. To limit it to those permission sets,"
    say "  set Permitted Users to \"Admin approved users are pre-authorized\" in its policies."
fi

if [ -n "$CARD_ID" ]; then
    step "Production: updating the sandbox card"
    if [ "$APP_KIND" = "connected app" ]; then
        LOGIN_URL="$(query_csv "$PROD" "SELECT StartUrl FROM ConnectedApplication WHERE Id = '$APP_ID'" tooling | cut -d, -f1)"
    else
        # For External Client Apps the link is <prod>/idp/login?app=<ID of the app's SAML settings record>.
        SAML_ID="$(query_csv "$PROD" "SELECT Id FROM ExtlClntAppSamlPlcyCnfg WHERE DeveloperName = '${APP_NAME}_samlPlcy'" tooling | cut -d, -f1)"
        LOGIN_URL=""
        [ -n "$SAML_ID" ] && LOGIN_URL="$PROD_URL/idp/login?app=${SAML_ID:0:15}"
    fi
    case "$LOGIN_URL" in
        *"/idp/login?app="*)
            NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
            sf data update record -o "$PROD" -s Sandbox_Card__c -i "$CARD_ID" \
                -v "IdP_Login_URL__c='$LOGIN_URL' Last_Linked__c=$NOW" >/dev/null
            say "Card updated: $LOGIN_URL"
            ;;
        *)
            say "Couldn't read the app's IdP-Initiated Login URL. Copy it from the app's page in Setup"
            say "and paste it into the card's IdP Login URL. The card turns Ready after a successful Test log in."
            ;;
    esac
fi

step "Done"
say "Now click Log in on the $NAME card to test."
