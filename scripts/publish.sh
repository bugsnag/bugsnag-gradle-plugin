#!/usr/bin/env bash

set -euo pipefail

# === Variables ===
# Gradle reads GRADLE_USER_HOME when it is set, not $HOME/.gradle
GRADLE_DIR="${GRADLE_USER_HOME:-$HOME/.gradle}"
KEY_FILE="$HOME/temp_key"
KEY_RING="$HOME/publishKey.gpg"
GRADLE_PROPERTIES="$GRADLE_DIR/gradle.properties"

# === GPG Key Setup ===
echo "$KEY" > "$KEY_FILE"
base64 --decode -i "$KEY_FILE" -o "$KEY_RING"

# === Gradle Configuration ===
mkdir -p "$GRADLE_DIR"
{
  echo "signing.keyId=$KEY_ID"
  echo "signing.password=$KEY_PASS"
  echo "signing.secretKeyRingFile=$KEY_RING"
  echo "NEXUS_USERNAME=$PUBLISH_USER"
  echo "NEXUS_PASSWORD=$PUBLISH_PASS"
  echo "nexusUsername=$PUBLISH_USER"
  echo "nexusPassword=$PUBLISH_PASS"
  echo "mavenCentralUsername=$PUBLISH_USER"
  echo "mavenCentralPassword=$PUBLISH_PASS"
  echo "gradle.publish.key=$GRADLE_PUBLISH_KEY"
  echo "gradle.publish.secret=$GRADLE_PUBLISH_SECRET"
} >> "$GRADLE_PROPERTIES"

# === Signing ===
# The macOS agents set up their own test signing key. -P has the highest precedence of
# any Gradle property source, so these pick the release key over anything the agent sets.
# (The password stays in gradle.properties; if it is overridden, signing fails loudly.)
SIGNING_ARGS=("-Psigning.keyId=$KEY_ID" "-Psigning.secretKeyRingFile=$KEY_RING")
GRADLE_FLAGS=(--no-daemon --max-workers=1)

# Fails unless every .asc under build/ was made by the release key ($KEY_ID).
verify_signatures() {
  echo "--- Checking signatures were made by key $KEY_ID"
  local gpg_bin
  gpg_bin=$(command -v gpg || command -v gpg1 || true)
  if [[ -z "$gpg_bin" ]]; then
    echo "ERROR: gpg not found, cannot check which key signed the artifacts" >&2
    exit 1
  fi

  local want gpg_home count=0 bad=0 file id
  want=$(echo "$KEY_ID" | tr '[:lower:]' '[:upper:]')
  gpg_home=$(mktemp -d)  # empty keyring: only reading packets, never the agent's keys

  while IFS= read -r file; do
    count=$((count + 1))
    id=$("$gpg_bin" --homedir "$gpg_home" --list-packets "$file" 2>/dev/null \
      | sed -n 's/.*keyid \([0-9A-Fa-f]*\).*/\1/p' | head -n 1 | tr '[:lower:]' '[:upper:]')
    if [[ -n "$id" && "$id" == *"$want" ]]; then
      echo "  ok   $id  $file"
    else
      echo "  BAD  ${id:-unreadable}  $file" >&2
      bad=$((bad + 1))
    fi
  done < <(find . -path ./bugsnag-cli -prune -o -path '*/build/*' -name '*.asc' -print)
  rm -rf "$gpg_home"

  if [[ "$count" -eq 0 ]]; then
    echo "ERROR: no .asc signature files found under build/" >&2
    exit 1
  fi
  if [[ "$bad" -gt 0 ]]; then
    echo "ERROR: $bad of $count signatures were not made by release key $KEY_ID; not publishing" >&2
    exit 1
  fi
}

# === Build and sign, then check before anything is uploaded ===
./gradlew clean publishToMavenLocal "${SIGNING_ARGS[@]}" "${GRADLE_FLAGS[@]}"
verify_signatures

# === Publish ===
# The Gradle Plugin Portal rejects a version that is already published, so set
# SKIP_PLUGIN_PORTAL=true to retry only the Maven Central upload after it failed.
GRADLE_TASKS=()
if [[ "${SKIP_PLUGIN_PORTAL:-}" == "true" ]]; then
  echo "--- SKIP_PLUGIN_PORTAL=true: skipping publishPlugins, publishing to Maven Central only"
else
  GRADLE_TASKS+=(publishPlugins)
fi
GRADLE_TASKS+=(publishAllPublicationsToOssrhStagingRepository)

./gradlew "${GRADLE_TASKS[@]}" "${SIGNING_ARGS[@]}" "${GRADLE_FLAGS[@]}"
# Check again in case anything was re-signed, before the staging repository is closed
verify_signatures

echo "--- Closing staging repository"
echo "Fetching staging repositories..."

REPOS_JSON=$(curl -s -u "$PUBLISH_USER:$PUBLISH_PASS" \
  "https://ossrh-staging-api.central.sonatype.com/manual/search/repositories")

if [[ -z "$REPOS_JSON" ]]; then
  echo "Failed to retrieve repository list. Check your credentials or network." >&2
  exit 1
fi

REPO_KEYS=($(echo "$REPOS_JSON" | jq -r '.repositories[] | select(.state == "open") | .key'))

if [[ "${#REPO_KEYS[@]}" -eq 0 ]]; then
  echo "No open repositories found."
  exit 1
elif [[ "${#REPO_KEYS[@]}" -gt 1 ]]; then
  echo "Multiple open repositories found. Please specify which one to close:"
  printf '%s\n' "${REPO_KEYS[@]}"
  exit 1
fi

REPO_KEY="${REPO_KEYS[0]}"
echo "Closing repository $REPO_KEY..."

URL="https://ossrh-staging-api.central.sonatype.com/manual/upload/repository/$REPO_KEY?publishing_type=user_managed"
RESPONSE=$(curl -s -w "\nHTTP_STATUS:%{http_code}" -X POST -u "$PUBLISH_USER:$PUBLISH_PASS" "$URL")

BODY=$(echo "$RESPONSE" | sed -n '/^HTTP_STATUS:/!p')
STATUS=$(echo "$RESPONSE" | sed -n 's/^HTTP_STATUS://p')

if [[ "$STATUS" != "200" ]]; then
  echo "Failed to close repository. HTTP Status: $STATUS"
  echo "$BODY" | jq -r
  exit 1
fi

echo "Repository $REPO_KEY closed successfully."

echo "Go to https://central.sonatype.com/ to release the final artefact."
