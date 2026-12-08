"""Inspect the iOS sample's exported bytes independently with Python's standard library."""
import json
from pathlib import Path
import struct
import sys
import zipfile

root = Path(sys.argv[1])
with zipfile.ZipFile(root / "demo.zip") as archive:
    assert archive.testzip() is None
    assert sorted(archive.namelist()) == ["ambient.npy", "color-readings.json", "flash.npy", "pair.json"]
    meta = json.loads(archive.read("pair.json"))
    assert meta["schema_version"] == 1 and meta["source_kind"] == "synthetic"
    assert meta["linear_confirmed"] and meta["alignment_confirmed"] and meta["demo_warm_light"]
    assert meta["input_domain"] == "linear_srgb" and meta["scale_reference"] == "unknown"
    values = []
    for name in ("ambient.npy", "flash.npy"):
        payload = archive.read(name)
        assert payload[:8] == b"\x93NUMPY\x01\x00"
        data_start = 10 + int.from_bytes(payload[8:10], "little")
        assert b"'shape': (192, 256, 3)" in payload[10:data_start]
        assert len(payload[data_start:]) == 192 * 256 * 3 * 4
        values.append(struct.unpack_from("<3f", payload, data_start + (96 * 256 + 128) * 12))
    assert all(abs(b - a - ink) < 1e-5 for a, b, ink in zip(*values, (.21, .075, .033)))
    assert all(abs(v - light * ink) < 1e-5 for v, light, ink in zip(values[0], (.72, .42, .24), (.21, .075, .033)))
    center = json.loads(archive.read("color-readings.json"))["measurements"][0]["reading"]
    encoded = [round((1.055 * (b - a)**(1 / 2.4) - .055) * 255) for a, b in zip(*values)]
    assert encoded == [center[k] for k in ("red", "green", "blue")]
    archive.extractall(root / "demo")

with zipfile.ZipFile(root / "sentinel.zip") as archive:
    assert archive.testzip() is None
    assert sorted(archive.namelist()) == ["ambient.dng", "color-readings.json", "flash.dng", "pair.json"]
    assert archive.read("ambient.dng") == bytes([1, 2]) and archive.read("flash.dng") == bytes([3, 4])
    meta = json.loads(archive.read("pair.json"))
    assert meta["source_kind"] == "unverified_capture"
    assert not any(meta[k] for k in ("linear_confirmed", "alignment_confirmed", "ambient_stable", "geometry_locked"))
    assert meta["ambient"]["exposure_s"] != meta["flash"]["exposure_s"]
    assert "aperture" not in meta["ambient"]
    log = json.loads(archive.read("color-readings.json"))
    assert log["schema_version"] == 1 and log["capture_id"] == meta["capture_id"]
    first, second = log["measurements"]
    assert first["target_name"] == "old case" and second["target_name"] == "old case / edge"
    assert first["point_x"] == .2 and first["point_y"] == .3
    assert first["reading"]["hex"] == "#463287" and not first["reading"]["is_paired"]
    assert first["reading"]["method"] == "flash_photo" and first["reading"]["note"] == "single-frame fallback"

with zipfile.ZipFile(root / "companion.zip") as archive:
    assert archive.testzip() is None
    assert set(archive.namelist()) == {"ambient.dng", "flash.dng", "pair.json", "ambient-preview.jpg",
                                      "flash-preview.jpg", "color-readings.json"}
    assert archive.read("ambient-preview.jpg") == bytes([10, 11])
    assert archive.read("flash-preview.jpg") == bytes([12, 13])
    measurement = json.loads(archive.read("color-readings.json"))["measurements"][0]
    assert measurement["target_name"] == "box / ORANGE" and measurement["lighting"] == "Warm"
    assert measurement["reading"]["hex"] == "#78571E"
print("Verified ZIP CRCs, original files, numerical demo, appended coordinates/names/methods/RGB and preview companions.")

roles = ("ambient-before", "torch-on", "ambient-after")
with zipfile.ZipFile(root / "torch-demo.zip") as archive:
    assert archive.testzip() is None
    assert set(archive.namelist()) == {"color-readings.json", "torch.json", *(f"{r}.npy" for r in roles)}
    meta = json.loads(archive.read("torch.json"))
    assert meta["schema_version"] == 2 and meta["acquisition_mode"] == "torch_off_on_off"
    assert meta["source_kind"] == "synthetic" and "flash" not in meta
    values = []
    for phase, frame in enumerate(meta["frames"]):
        assert frame["file"] == f"{roles[phase]}.npy"
        evidence = frame["evidence"]
        assert evidence["simulated_torch_level"] == (0.5 if phase == 1 else 0)
        assert evidence["media_timestamp_s"] == phase
        assert "torch" not in evidence and "exif_flash_fired" not in evidence
        payload = archive.read(frame["file"])
        data_start = 10 + int.from_bytes(payload[8:10], "little")
        values.append(struct.unpack_from("<3f", payload, data_start + (96 * 256 + 128) * 12))
    assert values[0] != values[2]
    difference = [on - (before + after) / 2 for before, on, after in zip(*values)]
    assert all(abs(channel - ink) < 1e-5 for channel, ink in zip(difference, (.21, .075, .033)))
    archive.extractall(root / "torch")

with zipfile.ZipFile(root / "torch-sentinel.zip") as archive:
    assert archive.testzip() is None
    assert set(archive.namelist()) == {"color-readings.json", "torch.json", *(f"{r}.dng" for r in roles),
                                      *(f"{r}-preview.jpg" for r in roles)}
    meta = json.loads(archive.read("torch.json"))
    assert meta["schema_version"] == 2 and meta["acquisition_mode"] == "torch_off_on_off"
    assert meta["source_kind"] == "unverified_capture"
    assert not any(meta[k] for k in ("linear_confirmed", "alignment_confirmed", "ambient_stable", "geometry_locked"))
    assert "flash" not in meta and "flash_file" not in meta
    assert len(meta["frames"]) == 3
    for phase, frame in enumerate(meta["frames"]):
        assert frame["file"] == f"{roles[phase]}.dng"
        assert archive.read(frame["file"]) == bytes([phase])
        assert archive.read(frame["preview"]) == bytes([64 + phase])
        evidence = frame["evidence"]
        assert evidence["exif_flash_fired"] is False and evidence["requested_flash"] is False
        assert evidence["torch"]["shutter_active"] == (phase == 1)
    measurements = json.loads(archive.read("color-readings.json"))["measurements"]
    assert len(measurements) == 2
    assert measurements[1]["reading"]["method"] == "torch_difference"
    assert measurements[1]["reading"]["torch_diagnostics"]["after_weight"] == .5
print("Verified separate torch schema, acquired and synthetic evidence, three independent files and torch diagnostics.")
