# Making a release

[← Back to the README](../README.md)

This page is only for you if you want to make a release. To just download one, go to [Releases](https://github.com/docmeth02/wired/releases).

```sh
scripts/build-dependencies.sh deps                   # OpenSSL for Apple Silicon, Intel and macOS 12
scripts/package.sh 2.0 deps build-release dist        # build, test and zip
```

The programs run on Apple Silicon and Intel. With Rosetta installed, the tests run for both. The products are signed ad hoc; see below for notarizing them.

Pushing a version tag such as `v2.0` does the same on GitHub and publishes the zip files as a release (`.github/workflows/release.yml`). A tag with a hyphen, such as `v2.0-rc1`, makes a prerelease. The version must be the one in `CMakeLists.txt`, which all programs show. Nothing runs on ordinary pushes.

The same tag also builds the Docker images for arm64 and x86-64, tests both with `docker/test.sh` and publishes them as `ghcr.io/docmeth02/wired` and `ghcr.io/docmeth02/wired-trackerd` (`.github/workflows/images.yml`). `v1.4.2` becomes `1.4.2`, `1.4` and `latest`, a prerelease such as `v2.0-beta1` only its own version, and the newest beta or release candidate also `beta`. To build the images of a version again with the security updates of Debian, run the workflow "Docker images" by hand with its tag; an older version doesn't replace a newer one.

## Notarizing

emily-elizabeth kindly signs and notarizes the releases. Anybody with a Developer ID can sign the files of a release and have Apple notarize them, without building anything. This needs Xcode, the certificate "Developer ID Application" with its key in the keychain, and once a login for the notary service. That asks for the Apple ID, the ID of the team and an app-specific password from account.apple.com:

```sh
xcrun notarytool store-credentials wired-notary
```

Then, for each release:

```sh
gh release download v1.4.2 --repo docmeth02/wired --dir unsigned
scripts/notarize.sh 1.4.2 "Developer ID Application" wired-notary unsigned notarized
gh release upload v1.4.2 notarized/* --repo docmeth02/wired --clobber     # replaces the files of the release
```

With `-` instead of `wired-notary` the script only signs, to try the programs before they are sent to Apple.
