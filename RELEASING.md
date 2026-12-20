# Releasing

Push a tag like `v0.2.0`, and the Release workflow builds the app for Apple Silicon and Intel, signs and notarizes it, and publishes `DeskTabs.dmg` and `DeskTabs.zip` on GitHub. Tags with a suffix, like `v0.2.0-beta.1`, are published as prereleases, which **Check for Updates…** doesn't offer. To package a build locally, run `./scripts/package-release.sh v0.2.0`; the files go in `dist/`. Local builds aren't notarized unless you set the variables described at the top of that script.

The workflow needs these repository secrets, and stops before building if one is missing:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERT_P12_BASE64` | Your *Developer ID Application* certificate and private key, base64-encoded |
| `DEVELOPER_ID_CERT_PASSWORD` | The password you chose when exporting the certificate |
| `NOTARY_KEY_P8` | The full text of an App Store Connect API key file (`AuthKey_….p8`) |
| `NOTARY_KEY_ID` | That key's ID |
| `NOTARY_ISSUER_ID` | The issuer ID shown above the list of keys |

1. In Keychain Access, under **My Certificates**, export the *Developer ID Application* certificate as a `.p12` with a password.
2. In App Store Connect, under **Users and Access → Integrations → App Store Connect API**, create a team key with the Developer role. The `.p8` file can only be downloaded once.
3. Add the secrets. `gh` prompts for each value that isn't piped in:

```bash
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERT_P12_BASE64
gh secret set DEVELOPER_ID_CERT_PASSWORD
gh secret set NOTARY_KEY_P8 < AuthKey_XXXXXXXXXX.p8
gh secret set NOTARY_KEY_ID
gh secret set NOTARY_ISSUER_ID
```

Then delete the `.p12`, and keep the `.p8` somewhere safe.
