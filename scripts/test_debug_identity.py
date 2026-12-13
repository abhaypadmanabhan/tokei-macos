"""Check the generated Xcode project without launching or signing the app."""
import json
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / 'AIUsageDashboard'
expected = {'AIUsageDashboardApp': 'ai.padzy.tokei'}


def check(project):
    data = subprocess.check_output(["plutil", "-convert", "json", "-o", "-", project])
    objects = json.loads(data)["objects"]
    found = {}
    for target in objects.values():
        if target.get("productType") != "com.apple.product-type.application":
            continue
        configs = objects[target["buildConfigurationList"]]["buildConfigurations"]
        found[target["name"]] = {objects[c]["name"]: objects[c]["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"]
                                 for c in configs if objects[c]["name"] in ("Debug", "Release")}
    wanted = {name: {"Debug": app_id + ".dev", "Release": app_id} for name, app_id in expected.items()}
    if found != wanted:
        raise SystemExit(f"Bundle ID mismatch in {project}: {found} expected {wanted}")
    print(found)


with tempfile.TemporaryDirectory() as output:
    subprocess.run(["xcodegen", "generate", "--project", output, "-q"], cwd=root, check=True)
    check(Path(output) / "AIUsageDashboard.xcodeproj/project.pbxproj")
