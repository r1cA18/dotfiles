# version / hash は各 1 行を維持すること (dot update の github-apps 段階の sed が依存)。
{
  lib,
  mkGithubReleaseApp,
}:
mkGithubReleaseApp {
  pname = "recordly";
  version = "2.0.0";
  owner = "webadderallorg";
  repo = "Recordly";
  # Apple Silicon ビルドのみ (Intel が必要になったら x64 dmg で分岐する)
  asset = "Recordly-arm64.dmg";
  hash = "sha256-9ndlEATHvzCDD5zVeu320mz7LqRvRqZh1+1i+sTljqY=";
  format = "dmg";
  description = "Screen recording and editing desktop app for demo videos";
  platforms = [ "aarch64-darwin" ];
  license = lib.licenses.unfree;
}
