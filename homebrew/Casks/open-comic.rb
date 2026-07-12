# Documentation: https://docs.brew.sh/Formula-Cookbook
# Homebrew Cask documentation: https://docs.brew.sh/Cask-Cookbook
#
# Usage (once a tap exists at greatdeepband/homebrew-tap):
#   brew install --cask greatdeepband/tap/open-comic
#
# Or install directly from this file:
#   brew install --cask ./homebrew/Casks/open-comic.rb

class OpenComic < Cask
  version "0.17.1"
  sha256 "a944f4fcd5d8e9c51da227f2146b78af4aa59495be3be7d9473ad177588269f1"

  url "https://github.com/greatdeepband/OpenComicOSX/releases/download/v#{version}/OpenComic-#{version}.zip"
  name "Open Comic"
  desc "Native macOS comic reader — CBZ, CBR, PDF, CBT, CB7"
  homepage "https://github.com/greatdeepband/OpenComicOSX"

  app "OpenComic.app", target: "Open Comic.app"

  zap trash: [
    "~/Library/Application Support/DC",
    "~/Library/Application Support/com.opncomic.open-comic",
    "~/Library/Application Support/com.opencomic.open-comic",
    "~/Library/Preferences/com.opncomic.open-comic.plist",
    "~/Library/Preferences/com.opencomic.open-comic.plist",
    "~/Library/Caches/com.opncomic.open-comic",
    "~/Library/Caches/com.opencomic.open-comic",
  ]
end
