# Template for Casks/calltap.rb in the tinkpa/homebrew-tap repository.
# release.yml fills in __VERSION__ and __SHA256__ (Packaging/homebrew/render-cask.sh)
# and pushes the result. The official homebrew/cask repo does not accept apps
# that fail Gatekeeper, which an unnotarized app does, hence our own tap.
# Do not strip the quarantine attribute here: users approve the app once with
# Open Anyway, and upgrades signed with the same certificate keep that approval.
cask "calltap" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/tinkpa/calltap/releases/download/v#{version}/CallTap-#{version}.dmg"
  name "CallTap"
  desc "Records calls as two tracks and transcribes them on-device"
  homepage "https://github.com/tinkpa/calltap"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on macos: ">= :sonoma"

  app "CallTap.app"

  uninstall quit: "io.github.tinkpa.calltap"

  # Recordings live in the library folder the user chose; zap never touches it.
  zap trash: [
    "~/Library/Application Support/io.github.tinkpa.calltap",
    "~/Library/Caches/io.github.tinkpa.calltap",
    "~/Library/HTTPStorages/io.github.tinkpa.calltap",
    "~/Library/Logs/io.github.tinkpa.calltap",
    "~/Library/Preferences/io.github.tinkpa.calltap.plist",
  ]

  caveats <<~EOS
    CallTap is signed but not notarized by Apple, so macOS blocks the first launch.
    Right-click > Open is not enough on macOS 15 and later. Instead:
      1. Open CallTap from /Applications and click Done in the warning.
      2. Open System Settings > Privacy & Security, scroll down and click Open Anyway.
      3. Enter your password, then click Open.
    You do this once; `brew upgrade` and in-app updates keep the approval.
    Details: https://github.com/tinkpa/calltap/blob/main/docs/INSTALL.md

    CallTap needs macOS 14.4 or later; transcription and summaries need macOS 26.
    Recording laws differ by place: see docs/CONSENT.md before you record anyone.
  EOS
end
