# Signing and releases

CallTap has no Apple Developer ID and is not notarized. Releases are signed
with one self-signed certificate, **"calltap Release"**, that never changes.
This document is for the maintainer who creates and keeps the signing
material. Contributors do not need any of it.

## Why one permanent certificate

A build signed with the certificate has this designated requirement (DR):

```
identifier "io.github.tinkpa.calltap" and certificate leaf = H"<cert SHA-1>"
```

It names the bundle ID and the certificate hash, not the build. macOS
privacy permissions (Microphone, System Audio Recording, Speech Recognition),
Sparkle and `brew upgrade` all check a new version against the old version's
DR, so as long as both stay the same, updates install without a Gatekeeper
prompt and keep every permission.

Therefore:

- **Never re-issue the certificate and never change the bundle ID.** Either
  resets every user's permissions and breaks in-app updates.
- The certificate lasts 30 years. Signatures are timestamped by Apple, which
  pins the signing time.
- Sparkle accepts an update if **either** its EdDSA signature **or** its code
  signature matches the installed app. The certificate's private key is
  therefore an update-signing key, as sensitive as the EdDSA key. Never rotate
  both in the same release: the one you keep vouches for the one you change.
- Keep each private key in exactly two places: the GitHub repository secret
  and your own offline vault. An agent or CI job never creates them.

## 1. Create the release certificate (once)

Run in an empty, private folder that is not synced to any cloud service:

```sh
openssl req -x509 -newkey rsa:3072 -sha256 -days 10950 -nodes \
  -keyout calltap-release.key -out calltap-release.crt \
  -subj "/CN=calltap Release" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning"

# -legacy matters: a .p12 made with OpenSSL 3's defaults fails
# `security import` with error -26276.
openssl pkcs12 -export -legacy -name "calltap Release" \
  -inkey calltap-release.key -in calltap-release.crt -out calltap-release.p12

# The SHA-1 that signs every release, upper case without colons:
openssl x509 -in calltap-release.crt -noout -fingerprint -sha1 | sed 's/.*=//; s/://g'
```

Choose a strong export password when asked. Store `calltap-release.p12` and
its password in your vault. Then put them in the repository secrets:

```sh
base64 -i calltap-release.p12 | gh secret set CALLTAP_CERT_P12_B64
gh secret set CALLTAP_CERT_P12_PASSWORD        # paste the export password
```

To sign releases on your own Mac as well, import the `.p12` into your login
keychain (`security import calltap-release.p12 -T /usr/bin/codesign`) and run
`Packaging/build-app.sh --sign <SHA-1>`. `security find-identity` reports the
certificate as not trusted; that is expected and does not stop `codesign`.
Then move the `.key`, `.crt` and `.p12` files out of the working folder.

## 2. Create the Sparkle EdDSA keys (once)

`generate_keys` ships with the Sparkle package that `swift build` downloads:

```sh
swift package resolve
.build/artifacts/sparkle/Sparkle/bin/generate_keys            # stores the private key in your login keychain, prints the public key
.build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private.key
gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle-private.key
gh variable set SPARKLE_PUBLIC_ED_KEY --body "<public key printed above>"
```

Store `sparkle-private.key` in your vault, then remove it from the working
folder. Do not put the public key in `App/Info.plist` (a test checks it is
absent): `Packaging/build-app.sh` writes `SPARKLE_PUBLIC_ED_KEY` into the
bundle as `SUPublicEDKey`. Release builds get it from the repository
variable; to test updates with a local build, export the same value first.
A build without it has an updater that refuses every update.

## 3. Repository setup (once)

- **GitHub Pages:** Settings › Pages › Deploy from a branch › `gh-pages`, root.
  `release.yml` creates the branch with the first release. The feed URL is
  `https://tinkpa.github.io/calltap/appcast.xml` (`SUFeedURL` in
  `App/Info.plist`).
- **Homebrew tap:** create the public repository `tinkpa/homebrew-tap`, then a
  fine-grained token with *Contents: read and write* on that repository only:
  `gh secret set HOMEBREW_TAP_TOKEN`. Without the token the release still
  succeeds and skips the cask bump with a warning.

## 4. Recording the identity

`Packaging/signing-identity.sh` reads the two lines below; `release.yml`
signs with the SHA-1 and fails if the built app's DR differs from the DR line.
Fill them in once, after step 1, keeping the exact format (the DR uses the
SHA-1 in lower case):

- Certificate SHA-1: `<CERT_SHA1>`
- Designated requirement: `identifier "io.github.tinkpa.calltap" and certificate leaf = H"<cert-sha1-lower-case>"`

Check them against a local signed build:

```sh
Packaging/build-app.sh --sign "$(Packaging/signing-identity.sh sha1)"
Packaging/signing-identity.sh verify build/CallTap.app
```

## 5. Releasing

```sh
git tag -a v1.2.0 -m "CallTap 1.2.0"
git push origin v1.2.0
```

`release.yml` then tests, imports the certificate into a temporary keychain,
builds a universal app (version from the tag, build number from the commit
count), signs it inside-out with hardened runtime, verifies the DR, builds and
signs the DMG, publishes the GitHub release, adds the release to the appcast
on `gh-pages`, bumps `Casks/calltap.rb` in the tap, and deletes the keychain.
Tags with a suffix (`v1.3.0-beta.1`) become GitHub pre-releases and are not
added to the appcast or the tap.

After each release, do the manual checks in `docs/ARCHITECTURE.md` §10: an
update from the previous version through Sparkle and through
`brew upgrade --cask` keeps every permission with no Gatekeeper prompt.

## Development builds

Use a separate local certificate (create it as in step 1 with
`CN=calltap Dev`; it never leaves your Mac) together with the `.dev` bundle
ID, so a development build never shares a permission record with the release:

```sh
Packaging/build-app.sh --dev --sign <dev cert SHA-1> --no-timestamp --install
```

Ad-hoc builds (no `--sign`) work too, but macOS treats every rebuild as a new
app and asks for permissions again.
