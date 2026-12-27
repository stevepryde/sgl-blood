import json
import sys
from pathlib import Path

import pytest

TOOL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOL))
from sources import GLB, Rig


@pytest.fixture
def config():
    return json.loads((TOOL / "example_kaze_manifest.json").read_text())


@pytest.fixture
def fixture():
    return TOOL / "fixtures"


@pytest.fixture
def rig(config, fixture):
    return Rig(GLB(fixture / "kaze.glb"), config)
