import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ShellTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.bin = self.directory / "bin"
        self.bin.mkdir()
        self.env = {
            **os.environ,
            "HOME": str(self.directory),
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "TMPDIR": str(self.directory),
            "WORKSHOP_ENV_FILE": str(self.directory / "workshop-env"),
        }
        for key in ("BASH_ENV", "ENV", "APIM_KEY", "APIM_URL",
                    "SUBSCRIPTION_KEY", "APIM_GATEWAY_URL"):
            self.env.pop(key, None)

    def executable(self, name, content):
        path = self.bin / name
        path.write_text(content)
        path.chmod(0o700)

    def run_shell(self, command, shell="bash", **kwargs):
        executable = shutil.which(shell)
        self.assertIsNotNone(executable, f"Install {shell} to test shell compatibility")
        flags = ["--noprofile", "--norc"] if shell == "bash" else ["-f"]
        return subprocess.run(
            [executable, *flags, "-c", command], cwd=ROOT, env=self.env,
            text=True, capture_output=True, timeout=15, **kwargs,
        )

    def test_environment_roundtrip_and_secret_redaction_in_both_shells(self):
        for shell in ("bash", "zsh"):
            with self.subTest(shell=shell):
                result = self.run_shell("""
source scripts/workshop-env.sh &&
set_var BASE_NAME "example workshop" &&
set_var BASE_NAME "updated workshop" &&
set_var SUBSCRIPTION_KEY 'synthetic-key-do-not-print' &&
show_vars &&
unset BASE_NAME &&
load_vars &&
[[ "$BASE_NAME" == "updated workshop" ]] &&
verify_vars BASE_NAME SUBSCRIPTION_KEY
""", shell)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("synthetic-key-do-not-print", result.stdout + result.stderr)
                saved = Path(self.env["WORKSHOP_ENV_FILE"])
                self.assertNotIn("SUBSCRIPTION_KEY=", saved.read_text())
                self.assertEqual(saved.stat().st_mode & 0o777, 0o600)
        missing = self.run_shell("source scripts/workshop-env.sh; verify_vars DOES_NOT_EXIST")
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("Missing exported variable", missing.stderr)

    def test_credential_helper_exports_without_printing_or_searching_elsewhere(self):
        self.executable("az", """#!/bin/bash
case "$*" in
  "apim list"*) [[ "$*" == *"--resource-group test-infra"* ]] || exit 99
    [[ "${MOCK_EMPTY:-}" == 1 ]] || printf 'test-apim\\n' ;;
  *"--query id"*) printf '/subscriptions/test/resourceGroups/test-infra/providers/Microsoft.ApiManagement/service/test-apim\\n' ;;
  *"--query gatewayUrl"*) printf 'https://test.example.invalid\\n' ;;
  rest*) [[ "$*" == *"https://management.azure.com/subscriptions/test/"* ]] || exit 99
    printf 'synthetic-subscription-key\\n' ;;
  *) exit 99 ;;
esac
""")
        self.env["RESOURCE_GROUP"] = "test-infra"
        for shell in ("bash", "zsh"):
            with self.subTest(shell=shell):
                result = self.run_shell("""
source scripts/get-apim-credentials.sh &&
[[ "$SUBSCRIPTION_KEY" == synthetic-subscription-key ]] &&
[[ "$APIM_KEY" == "$SUBSCRIPTION_KEY" ]] &&
[[ "$APIM_URL" == https://test.example.invalid ]] &&
[[ "$API_URL" == https://test.example.invalid/api ]] &&
printenv SUBSCRIPTION_KEY >/dev/null
""", shell)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("synthetic-subscription-key", result.stdout + result.stderr)
        self.env["MOCK_EMPTY"] = "1"
        result = self.run_shell("source scripts/get-apim-credentials.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No APIM instance found", result.stderr)

    def test_load_duration_authentication_and_worker_failure(self):
        self.executable("hey", """#!/bin/bash
printf '%s\\n' "$*" >> "$TMPDIR/hey-args"
[[ "${MOCK_HEY_FAIL:-}" != 1 ]] || exit 3
printf 'Summary:\\n  Requests/sec: 1\\nStatus code distribution:\\n  [200] 1 responses\\n'
""")
        self.env.update(APIM_GATEWAY_URL="https://test.example.invalid/",
                        SUBSCRIPTION_KEY="synthetic-key")
        for arguments in ("--duration 7", "7", "--verbose --duration 7"):
            with self.subTest(arguments=arguments):
                (self.directory / "hey-args").unlink(missing_ok=True)
                result = self.run_shell(f"bash scripts/load-test-apim.sh {arguments}")
                self.assertEqual(result.returncode, 0, result.stderr)
                lines = (self.directory / "hey-args").read_text().splitlines()
                self.assertEqual(len(lines), 4)
                self.assertTrue(all("-z 7s" in line for line in lines))
                self.assertTrue(all("Ocp-Apim-Subscription-Key: synthetic-key" in line for line in lines))
                self.assertTrue(all("https://test.example.invalid/api/api/items" in line for line in lines))
                self.assertIn('"price":1.0', next(line for line in lines if "-m POST" in line))
                self.assertNotIn("synthetic-key", result.stdout + result.stderr)
        self.env["MOCK_HEY_FAIL"] = "1"
        result = self.run_shell("bash scripts/load-test-apim.sh --duration 7")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("load generator failed", result.stdout)
        for arguments in ("--duration", "--duration 0", "--duration nope", "--unknown"):
            self.assertNotEqual(self.run_shell(f"bash scripts/load-test-apim.sh {arguments}").returncode, 0)
        self.env.pop("SUBSCRIPTION_KEY")
        result = self.run_shell("bash scripts/load-test-apim.sh 7")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("environment variable is required", result.stdout)

    def test_retry_cleanup_is_guarded_and_stops_after_success(self):
        self.env.update(
            RESOURCE_GROUP="test-workshop", BASE_NAME="test",
            ACR_LOGIN_SERVER="test.azurecr.io", MOCK_CASE="empty-failed",
        )
        self.executable("az", """#!/bin/bash
id=/subscriptions/test-sub/resourceGroups/test-workshop/providers/Microsoft.App/managedEnvironments/test-dev-cae-abc
case "$1 $2 $3" in
  "account show --query") printf 'test-sub\\n' ;;
  "resource list --subscription")
    [[ -f "$TMPDIR/deleted" ]] || printf '%s\\n' "$id" ;;
  "resource show --subscription")
    if [[ "$MOCK_CASE" == healthy ]]; then printf 'Succeeded\\n'; else printf 'Failed\\n'; fi ;;
  "rest --subscription test-sub")
    [[ "$MOCK_CASE" != inventory-error ]] || exit 2
    if [[ "$*" != *"--query nextLink"* && "$MOCK_CASE" == attached ]]; then
      printf '/subscriptions/test-sub/resourceGroups/other/providers/Microsoft.App/jobs/job\\t%s\\n' "$id"
    fi ;;
  "resource delete --subscription")
    [[ "$*" == *"--ids $id "* ]] || exit 99
    printf 'delete\\n' >> "$TMPDIR/actions"; touch "$TMPDIR/deleted" ;;
  "resource wait --subscription") printf 'wait\\n' >> "$TMPDIR/actions" ;;
  "deployment group create")
    if [[ ! -f "$TMPDIR/attempted" ]]; then
      touch "$TMPDIR/attempted"; printf 'capacity failure\\n' >&2; exit 1
    fi
    printf 'success\\n' >> "$TMPDIR/actions" ;;
  *) printf 'Unexpected Azure command\\n' >&2; exit 99 ;;
esac
""")
        self.executable("sleep", """#!/bin/bash
[[ "$1" == 900 ]] || exit 99
printf 'sleep\\n' >> "$TMPDIR/actions"
""")
        for case in ("attached", "inventory-error", "empty-failed", "healthy"):
            with self.subTest(case=case):
                for name in ("deleted", "actions", "attempted"):
                    (self.directory / name).unlink(missing_ok=True)
                self.env["MOCK_CASE"] = case
                result = self.run_shell("bash retry.sh test-dev-cae-abc", input="y\nsynthetic-password\n")
                actions = (self.directory / "actions").read_text() if (self.directory / "actions").exists() else ""
                if case in ("attached", "inventory-error"):
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(actions, "")
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(actions.count("success"), 1)
                    self.assertEqual(actions.count("sleep"), 1)
                    self.assertEqual("delete" in actions, case == "empty-failed")
                    if case == "empty-failed":
                        self.assertLess(actions.index("wait"), actions.index("success"))
        cancelled = self.run_shell("bash retry.sh test-dev-cae-abc", input="n\n")
        self.assertNotEqual(cancelled.returncode, 0)
        self.assertIn("no resources changed", cancelled.stdout)


class BicepTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.templates = {}
        for path in sorted((ROOT / "infra").glob("*.bicep")):
            result = subprocess.run(
                ["az", "bicep", "build", "--file", str(path), "--stdout"],
                cwd=ROOT, text=True, capture_output=True, timeout=120,
            )
            if result.returncode:
                raise AssertionError(f"{path.name}: {result.stderr}")
            cls.templates[path.name] = json.loads(result.stdout)

    def test_alerts_are_exact_and_do_not_redeploy_application(self):
        template = self.templates["alerts.bicep"]
        rules = template["variables"]["rules"]
        self.assertEqual([(r["metric"], r["threshold"]) for r in rules],
                         [("CpuPercentage", 70), ("MemoryPercentage", 80)])
        resources = template["resources"]
        if isinstance(resources, dict):
            created = [r for r in resources.values() if not r.get("existing")]
        else:
            created = resources
        self.assertEqual(len(created), 1)
        self.assertEqual(created[0]["type"], "Microsoft.Insights/metricAlerts")
        properties = created[0]["properties"]
        self.assertEqual(properties["severity"], 1)
        self.assertEqual(properties["windowSize"], "PT1M")
        self.assertEqual(properties["evaluationFrequency"], "PT1M")
        criterion = properties["criteria"]["allOf"][0]
        self.assertEqual(criterion["operator"], "GreaterThan")
        self.assertEqual(criterion["timeAggregation"], "Average")
        self.assertEqual(criterion["dimensions"],
                         [{"name": "podName", "operator": "Include", "values": ["*"]}])

    def test_regional_monitoring_and_gateway_scopes_remain_separate(self):
        resources = self.templates["apps.bicep"]["resources"]
        self.assertIn("regionalMonitoring", resources["containerApps"]["dependsOn"])
        for name in ("existingLogAnalytics", "existingAppInsights"):
            self.assertTrue(resources[name]["existing"])
            self.assertNotIn("resourceGroup", resources[name])
        gateway = resources["apimConfiguration"]
        self.assertEqual(gateway["condition"], "[parameters('configureApiManagement')]")
        self.assertEqual(gateway["resourceGroup"], "[parameters('infrastructureResourceGroupName')]")
        self.assertIn("infrastructureUniqueSuffix", gateway["properties"]["parameters"]["appInsightsName"]["value"])
        app_template = resources["containerApps"]["properties"]["template"]
        self.assertTrue(app_template["parameters"]["useWorkloadProfiles"]["defaultValue"])
        properties = json.dumps(app_template["resources"]["containerApp"]["properties"])
        self.assertIn("uriComponent(parameters('postgresAdminPassword'))", properties)
        self.assertIn("uriComponent(parameters('postgresAdminUsername'))", properties)

    def test_monitoring_only_entrypoint_has_no_credentials_or_app_mutations(self):
        template = self.templates["monitoring.bicep"]
        self.assertNotIn("postgresAdminPassword", template["parameters"])
        child = template["resources"]["monitoring"]["properties"]["template"]
        self.assertEqual({r["type"] for r in child["resources"].values()},
                         {"Microsoft.OperationalInsights/workspaces", "Microsoft.Insights/components"})
        for name in ("logAnalyticsSharedKey", "appInsightsConnectionString"):
            self.assertEqual(child["outputs"][name]["type"].lower(), "securestring")
            self.assertNotIn(name, template["outputs"])


if __name__ == "__main__":
    unittest.main()
