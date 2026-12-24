# Releasing

Push a tag like `v0.2.0`, and the Release workflow builds the app for Apple Silicon and Intel, signs and notarizes it, and publishes `DeskTabs.dmg` and `DeskTabs.zip` on GitHub. It also publishes `appcast.xml`, the signed feed that installed copies read to update themselves with [Sparkle](https://sparkle-project.org). Tags with a suffix, like `v0.2.0-beta.1`, are published as prereleases, which installed copies aren't offered. To package a build locally, run `./scripts/package-release.sh v0.2.0`; the files go in `dist/`. Local builds aren't notarized unless you set the variables described at the top of that script.

The workflow needs these repository secrets, and stops before building if one is missing:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERT_P12_BASE64` | Your *Developer ID Application* certificate and private key, base64-encoded |
| `DEVELOPER_ID_CERT_PASSWORD` | The password you chose when exporting the certificate |
| `NOTARY_KEY_P8` | The full text of an App Store Connect API key file (`AuthKey_….p8`) |
| `NOTARY_KEY_ID` | That key's ID |
| `NOTARY_ISSUER_ID` | The issuer ID shown above the list of keys |
| `SPARKLE_PRIVATE_KEY` | The private half of the [update signing key](#update-signing-key) |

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

## Update signing key

Installed copies only accept updates signed with this key. Set it up once, before the first release with Sparkle:

1. Run `swift package resolve`, which downloads Sparkle's tools.
2. Create the key. The private half is saved in your login keychain, and the public half is printed:

   ```bash
   .build/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

3. Add the public key to `Resources/Info.plist`, and commit it:

   ```xml
   <key>SUPublicEDKey</key><string>YOUR_PUBLIC_KEY</string>
   ```

4. Export the private key and add it as a secret:

   ```bash
   .build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key
   gh secret set SPARKLE_PRIVATE_KEY < sparkle-private-key
   ```

Save the exported file in a password manager, then delete it. Never commit it. If you lose the key, you can ship a new one in an update signed with the same Developer ID certificate, but never change the key and the certificate in the same release.

Updates are offered by build number, which is the commit count. Each release needs at least one new commit, except that a final release can use the same commit as its beta.

To release an existing tag, run the workflow by hand. An older version won't replace a newer one as the latest release. Tags up to `v0.3.0` can't be released again, because they don't have the update feed script.
