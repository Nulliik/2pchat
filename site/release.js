(() => {
  const upgrade = document.getElementById("upgrade");
  function showUpgrade() {
    if (location.hash === "#upgrade") upgrade.open = true;
  }
  showUpgrade();
  window.addEventListener("hashchange", showUpgrade);
  document.querySelectorAll('a[href="#upgrade"]').forEach((link) => {
    link.addEventListener("click", () => { upgrade.open = true; });
  });

  const repository = "https://github.com/Nulliik/2pchat";
  const api = "https://api.github.com/repos/Nulliik/2pchat/releases?per_page=30";
  const packages = [...document.querySelectorAll("[data-package]")];
  const checksums = document.querySelector("[data-checksums]");
  const releaseLinks = [...document.querySelectorAll("[data-release]")];
  const fallback = releaseLinks[0].textContent.slice(1).split(".").map(Number);

  // The releases endpoint includes Preview releases as well as regular ones.
  function compare(a, b) {
    return a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
  }

  async function updateDownloads() {
    const response = await fetch(api, {
      credentials: "omit",
      referrerPolicy: "no-referrer",
      signal: AbortSignal.timeout(4500),
    });
    if (!response.ok) return;
    const releases = await response.json();
    if (!Array.isArray(releases)) return;

    const candidates = releases.flatMap((release) => {
      const match = /^flutter-v(\d+\.\d+\.\d+)$/.exec(release?.tag_name);
      if (!match || release.draft || !Array.isArray(release.assets)) return [];
      const version = match[1];
      const parts = version.split(".").map(Number);
      if (compare(parts, fallback) <= 0) return [];
      const base = repository + "/releases/download/" + release.tag_name + "/";
      const assets = new Set(release.assets.map((asset) => asset?.browser_download_url));
      const urls = packages.map((link) => base + "2PChat-Preview-" + version + "-" + link.dataset.package);
      if (!urls.every((url) => assets.has(url)) || !assets.has(base + "SHA256SUMS.txt")) return [];
      return [{ version, parts, urls, base, tag: release.tag_name }];
    });
    const latest = candidates.sort((a, b) => compare(b.parts, a.parts))[0];
    if (!latest) return;

    packages.forEach((link, index) => { link.href = latest.urls[index]; });
    checksums.href = latest.base + "SHA256SUMS.txt";
    for (const link of releaseLinks) {
      link.href = repository + "/releases/tag/" + latest.tag;
      link.textContent = "v" + latest.version;
    }
  }

  updateDownloads().catch(() => {
    // Network errors, rate limits and older browsers retain the static links.
  });
})();
