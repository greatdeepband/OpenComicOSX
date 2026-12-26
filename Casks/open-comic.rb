# Install:
#   brew tap greatdeepband/open-comic https://github.com/greatdeepband/OpenComicOSX
#   brew install --cask open-comic

cask "open-comic" do
  version "1.0"
  sha256 "eb14ba48fa550be9a132f0a5410047cae0e997eb80b996ae7d3010aa90c00358"

  url "https://github.com/greatdeepband/OpenComicOSX/releases/download/v#{version}/OpenComic-#{version}.zip"
  name "Open Comic"
  desc "Comic reader for CBZ, CBR, CB7, CBT and PDF"
  homepage "https://github.com/greatdeepband/OpenComicOSX"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "OpenComic.app", target: "Open Comic.app"

  zap trash: [
    "~/Library/Application Support/com.opencomic.open-comic",
    "~/Library/Application Support/com.opncomic.open-comic",
    "~/Library/Application Support/DC",
    "~/Library/Caches/com.opencomic.open-comic",
    "~/Library/Caches/com.opncomic.open-comic",
    "~/Library/Preferences/com.opencomic.open-comic.plist",
    "~/Library/Preferences/com.opncomic.open-comic.plist",
  ]
end
