import { afterEach, expect, test } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const roots: string[] = [];
const scriptPath = resolve("nix/home-manager/programs/rwc-power.sh");

afterEach(() => {
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

function createHarness(options: {
  hostname?: string;
  sshFailOn?: string;
  sshSucceedAfter?: number;
  tailscaleOut?: string;
} = {}) {
  const root = mkdtempSync(join(tmpdir(), "rwc-power-test-"));
  roots.push(root);
  const binDir = join(root, "bin");
  const homeDir = join(root, "home");
  const logFile = join(root, "calls.log");
  const counterFile = join(root, "ssh-count");
  mkdirSync(binDir, { recursive: true });
  mkdirSync(homeDir, { recursive: true });

  const writeBin = (name: string, body: string) => {
    const file = join(binDir, name);
    writeFileSync(file, `#!/usr/bin/env bash\nset -euo pipefail\n${body}\n`);
    chmodSync(file, 0o755);
  };

  writeBin(
    "uname",
    `if [[ "\${1:-}" == "-n" ]]; then echo ${JSON.stringify(options.hostname ?? "rmb.local")}; else /usr/bin/uname "$@"; fi`,
  );
  writeBin("wakeonlan", `printf 'wakeonlan %s\\n' "$*" >> ${JSON.stringify(logFile)}`);
  writeBin("sleep", "exit 0");
  writeBin("timeout", 'shift; exec "$@"');
  writeBin(
    "tailscale",
    `printf '%s\\n' ${JSON.stringify(options.tailscaleOut ?? "100.95.249.54 rwc windows active")}`,
  );
  writeBin(
    "ssh",
    `
printf 'ssh %s\\n' "$*" >> ${JSON.stringify(logFile)}
${
  options.sshFailOn
    ? `if [[ "$*" == *${JSON.stringify(options.sshFailOn)}* ]]; then exit 255; fi`
    : ""
}
${
  options.sshSucceedAfter
    ? `
if [[ "$*" == *" rwc hostname"* ]]; then
  n=0
  [[ -f ${JSON.stringify(counterFile)} ]] && n="$(cat ${JSON.stringify(counterFile)})"
  n=$((n + 1))
  echo "$n" > ${JSON.stringify(counterFile)}
  if [[ "$n" -lt ${options.sshSucceedAfter} ]]; then exit 255; fi
fi`
    : ""
}
exit 0
`,
  );

  const run = (args: string[], extraEnv: Record<string, string> = {}) => {
    const result = Bun.spawnSync(["bash", "-euo", "pipefail", scriptPath, ...args], {
      env: {
        ...process.env,
        HOME: homeDir,
        PATH: `${binDir}:${process.env.PATH ?? ""}`,
        RWC_MAC: "",
        RWC_BROADCAST: "",
        ...extraEnv,
      },
      stdout: "pipe",
      stderr: "pipe",
    });
    const calls = (() => {
      try {
        return readFileSync(logFile, "utf8").trim().split("\n").filter(Boolean);
      } catch {
        return [];
      }
    })();
    return {
      code: result.exitCode,
      out: result.stdout.toString(),
      err: result.stderr.toString(),
      calls,
    };
  };

  return { root, homeDir, run };
}

test("wake fails cleanly when MAC is not configured", () => {
  const { run } = createHarness();
  const res = run(["wake"]);
  expect(res.code).toBe(1);
  expect(res.err).toContain("MAC address not set");
  expect(res.calls).toEqual([]);
});

test("wake reads MAC and broadcast from ~/.config/rwc ignoring comments and relays via homelab", () => {
  const { homeDir, run } = createHarness({ hostname: "rmb.local" });
  mkdirSync(join(homeDir, ".config/rwc"), { recursive: true });
  writeFileSync(join(homeDir, ".config/rwc/mac"), "# wired NIC\n\n  AA:BB:CC:DD:EE:FF  \n");
  writeFileSync(join(homeDir, ".config/rwc/broadcast"), "192.168.1.255\n");

  const res = run(["wake"]);
  expect(res.code).toBe(0);
  expect(res.calls).toEqual([
    "ssh -o ConnectTimeout=5 -o BatchMode=yes homelab -- wakeonlan -i 192.168.1.255 AA:BB:CC:DD:EE:FF",
  ]);
});

test("wake falls back to local wakeonlan when homelab relay fails and skips relay on homelab or --local", () => {
  const fallback = createHarness({ hostname: "rmb", sshFailOn: "homelab" });
  const fbRes = fallback.run(["wake"], { RWC_MAC: "AA:BB:CC:DD:EE:FF" });
  expect(fbRes.code).toBe(0);
  expect(fbRes.err).toContain("falling back to local LAN broadcast");
  expect(fbRes.calls).toEqual([
    "ssh -o ConnectTimeout=5 -o BatchMode=yes homelab -- wakeonlan -i 192.168.0.255 AA:BB:CC:DD:EE:FF",
    "wakeonlan -i 192.168.0.255 AA:BB:CC:DD:EE:FF",
  ]);

  const localFlag = createHarness({ hostname: "rmb" });
  const localRes = localFlag.run(["wake", "--local"], { RWC_MAC: "AA:BB:CC:DD:EE:FF" });
  expect(localRes.code).toBe(0);
  expect(localRes.calls).toEqual(["wakeonlan -i 192.168.0.255 AA:BB:CC:DD:EE:FF"]);

  const onHomelab = createHarness({ hostname: "homelab" });
  const hlRes = onHomelab.run(["wake"], { RWC_MAC: "AA:BB:CC:DD:EE:FF" });
  expect(hlRes.code).toBe(0);
  expect(hlRes.calls).toEqual(["wakeonlan -i 192.168.0.255 AA:BB:CC:DD:EE:FF"]);
});

test("wake --wait polls SSH until rwc responds", () => {
  const { run } = createHarness({ hostname: "homelab", sshSucceedAfter: 3 });
  const res = run(["wake", "--wait"], { RWC_MAC: "AA:BB:CC:DD:EE:FF" });
  expect(res.code).toBe(0);
  expect(res.out.trim()).toBe("rwc is up");
  expect(res.calls.filter((line) => line.includes("rwc hostname"))).toHaveLength(3);
});

test("sleep, shutdown, status, sunshine-ui and unknown command behave as expected", () => {
  const { run } = createHarness();
  expect(run(["sleep"]).calls[0]).toContain("SetSuspendState");
  expect(run(["shutdown"]).calls[1]).toContain("shutdown /s /t 0");

  const statusRes = run(["status"]);
  expect(statusRes.code).toBe(0);
  expect(statusRes.out).toContain("100.95.249.54 rwc");
  expect(statusRes.out).toContain("ssh: reachable");

  const uiRes = run(["sunshine-ui", "48990"]);
  expect(uiRes.code).toBe(0);
  expect(uiRes.calls.at(-1)).toBe("ssh -N -L 127.0.0.1:48990:127.0.0.1:47990 rwc");

  const bad = run(["bogus"]);
  expect(bad.code).toBe(2);
  expect(bad.err).toContain("unknown command: bogus");
});
