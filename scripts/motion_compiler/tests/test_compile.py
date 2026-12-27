import json
import subprocess
import sys
from pathlib import Path

import numpy as np
import pytest

from train_actions import read_take
from train_transitions import verified

TOOL = Path(__file__).resolve().parents[1]


def test_compile_for_playback_and_training(tmp_path, config, fixture):
    # Rig and animation exports in different directories can share a basename.
    animation = tmp_path / "kaze.glb"
    animation.write_bytes((fixture / "kaze.glb").read_bytes())
    config["sources"][0]["motion"] = str(animation)
    (tmp_path / "recipe.json").write_text(json.dumps(config))

    # Run from another project. Only the paths inside the recipe use --base-dir.
    subprocess.run(
        [
            sys.executable, TOOL / "compile.py", "recipe.json",
            "--base-dir", TOOL.parents[1], "--out", "motion",
        ],
        cwd=tmp_path,
        check=True,
    )
    output = tmp_path / "motion"
    report = json.loads((output / "qa_report.json").read_text())
    assert report["max_penetration_mm"] < 1
    assert report["stance_intervals"] > 0

    # The trainer must see gravity through the complete flight, including
    # both transitions between grounded frames and frames without support.
    record = json.loads((output / "provenance.json").read_text())
    outputs = record["outputs"]
    take = read_take(output, "cast.sgmt", outputs)
    height = take[4:16, 1] + take[4:16, 5]
    np.testing.assert_allclose(np.diff(height, n=2) * 60**2, -9.81, atol=0.001)

    # A stale report must prevent training on a changed but still readable take.
    action = output / "cast.sgmt"
    edited = bytearray(action.read_bytes())
    edited[-4] ^= 1  # Change the low bit of the last quaternion component.
    action.write_bytes(edited)
    with pytest.raises(ValueError, match="differs from its source record"):
        read_take(output, "cast.sgmt", outputs)

    # The transition trainer must also bind the correct export before
    # retargeting and reject changes even when the rig has stayed the same.
    source = record["sources"][0]
    verified(source, "motion")
    animation.write_bytes(animation.read_bytes()[:-1])
    with pytest.raises(ValueError, match="differs from its source record"):
        verified(source, "motion")
