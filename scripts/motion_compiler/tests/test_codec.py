import struct

import numpy as np
import pytest
from scipy.spatial.transform import Rotation

import sgmm
from sources import Take


def take(n):
    rng = np.random.default_rng(104)
    r = Rotation.random(n * 22, random_state=rng).as_matrix().reshape(n, 22, 3, 3)
    return Take(np.zeros((n, 4)), rng.normal(size=(n, 3)), r, rng.random((n, 2)))


def test_contact_quantization_preserves_foot_lock_decisions():
    # Rounding to UNORM16 alone would put both adjacent values on the
    # same side of the foot lock/start and release thresholds.
    thresholds = np.array([0.32, 0.65], "f4")
    samples = np.stack([np.nextafter(thresholds, 0), thresholds, np.nextafter(thresholds, 1)])
    support = sgmm._contacts(samples).astype("f4") / 65535
    assert (support[:2] <= thresholds).all()
    assert (support[2] > thresholds).all()


def test_reject_overflowing_block_range(rig):
    # Each take has zero vertical hip velocity. Only the shared block's
    # max - min exceeds f32, so a feature overflow cannot mask this defect.
    low, high = take(37), take(37)
    low.hip[:, 1] = -1.8e38
    high.hip[:, 1] = 1.8e38
    with np.errstate(over="ignore"), pytest.raises(ValueError, match="Overflowing block range"):
        sgmm.encode(rig, [low, high])


def test_invalid_sections(rig):
    t = take(37)
    t.rot[:] = np.eye(3)
    valid = sgmm.encode(rig, [t])
    ranges = 144 + 37 * 120
    first = ranges + (3 + 22 * 4) * 8
    for index, patch in [
        (0, b"XXXX"),
        (4, b"\x02"),
        (16, b"\x01"),
        (140, b"\x23"),
        (144, struct.pack("<f", np.nan)),
        (first + 27, b"\xff"),
        (ranges + 24, struct.pack("<6f", *([0.57745] * 6))),
        (ranges + 48, struct.pack("<ff", 0.5, 0.5)),
    ]:
        with pytest.raises(ValueError):
            sgmm.decode(valid[:index] + patch + valid[index + len(patch) :])
    for invalid in [valid[:-1], valid + b"0"]:
        with pytest.raises(ValueError):
            sgmm.decode(invalid)


def test_sgl_bake_reference(rig, fixture):
    # Independent excerpt and original index from SGL's character_motion test.
    a = np.fromfile(fixture / "bake_samples.bin", "<f4").reshape(-1, 96)
    rotations = Rotation.from_quat(a[:, 8:].reshape(-1, 4)).as_matrix().reshape(-1, 22, 3, 3)
    t = Take(np.insert(a[:, :3], 1, 0, axis=1), a[:, 3:6], rotations, a[:, 6:8])
    rows = sgmm.features(rig, t)
    reference = np.fromfile(fixture / "walk_features.bin", "<f4").reshape(-1, 30)
    np.testing.assert_allclose(rows[:220], reference, atol=0.0001)
    np.testing.assert_allclose(
        sgmm.weights([rows])[[0, 2, 12, 15, 18, 21, 24, 27]],
        [15.618969, 12.495175, 14.542425, 1.9998793, 13.791258, 1.614024, 4.9088883, 0.29061294],
        atol=0.0001,
    )


def test_weights_use_searchable_population():
    a, b = np.zeros((38, 30), "f4"), np.zeros((38, 30), "f4")
    # Eligible values are -1, 1, -1, 1 (unit deviation), except the constant hip group.
    for table in (a, b):
        table[:2] = np.array([-1, 1])[:, None]
        table[:2, 24:27] = 7
        table[2:] = 1e6
    expected = [2.75, 2.75, 2.2, 2.2] * 3 + ([1.0] * 3 + [0.7] * 3) * 2 + [0.0] * 3 + [0.4] * 3
    np.testing.assert_array_equal(sgmm.weights([a, b]), np.array(expected, "f4"))


def test_reject_window_past_action_end():
    with pytest.raises(ValueError, match="warp window"):
        sgmm.action(take(3), [0, 3])
