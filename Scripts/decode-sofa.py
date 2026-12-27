#!/usr/bin/env python3
"""Strict offline bridge from local SOFA files to Jacket's decoded HRIR schema.
Requires netCDF4; no dependency is added to the app or to the render callback.
"""
import argparse
import json
from pathlib import Path

import netCDF4
import numpy as np


def require(condition, detail):
    if not condition:
        raise ValueError(detail)


def label(obj, key):
    item = getattr(obj, key, "")
    require(isinstance(item, str), f"{key}: expected text")
    return item.strip().lower()


def read(ds, name, dimensions):
    require(name in ds.variables, f"{name}: required")
    var = ds.variables[name]
    require(var.dimensions in dimensions and var.dtype.kind in "fi", f"{name}: unsupported dimensions or type")
    var.set_auto_maskandscale(False)
    require(not {"scale_factor", "add_offset", "_Unsigned", "_FillValue", "missing_value"} & set(var.ncattrs()),
            f"{name}: encoded/missing samples unsupported")
    data = np.asarray(var[:], dtype="float64")
    require(np.isfinite(data).all() and (np.abs(data) <= 1e10).all(), f"{name}: invalid samples")
    return data


def decode(path):
    path = Path(path)
    require(path.is_file() and path.stat().st_size <= 128 * 1024 * 1024, "expected a local SOFA file <= 128 MiB")
    with netCDF4.Dataset(str(path.resolve()), "r") as ds:
        require(label(ds, "Conventions") == "sofa"
                and label(ds, "SOFAConventions") == "simplefreefieldhrir"
                and label(ds, "SOFAConventionsVersion") in {"1.0", "1.1"}
                and label(ds, "DataType") == "fir"
                and label(ds, "RoomType") == "free field", "only free-field SimpleFreeFieldHRIR 1.0/1.1 FIR")
        require(not ds.groups, "nested groups unsupported")
        for key, n in {"I": 1, "C": 3, "R": 2, "E": 1}.items():
            require(key in ds.dimensions and len(ds.dimensions[key]) == n, f"invalid {key} dimension")
        require("M" in ds.dimensions and "N" in ds.dimensions, "missing M/N dimensions")
        m, n = map(lambda key: len(ds.dimensions[key]), ("M", "N"))
        # Match or undercut the Swift reference's limits; check before reading dense arrays.
        require(2 <= m <= 8192 and 1 <= n <= 32768 and 2*m*n <= 2_000_000, "IR grid too large or empty")

        def cartesian(name):
            v = ds.variables.get(name)
            require(v is not None and label(v, "Type") == "cartesian" and label(v, "Units") in {"metre", "meter"},
                    f"{name}: expected cartesian metres")

        for name in ("ListenerPosition", "ListenerView", "ReceiverPosition", "EmitterPosition"):
            cartesian(name)
        pos = read(ds, "ListenerPosition", {("I", "C")})[0]
        view = read(ds, "ListenerView", {("I", "C")})[0]
        up = read(ds, "ListenerUp", {("I", "C")})[0]
        emitter = read(ds, "EmitterPosition", {("E", "C", "I")})
        receiver = read(ds, "ReceiverPosition", {("R", "C", "I")})[:, :, 0]
        require((pos == [0, 0, 0]).all() and (view == [1, 0, 0]).all() and (up == [0, 0, 1]).all()
                and (emitter == 0).all() and receiver[0, 1] * receiver[1, 1] < 0, "unsupported listener/ear/emitter geometry")
        src = read(ds, "SourcePosition", {("M", "C")})
        source = ds.variables["SourcePosition"]
        types = label(source, "Type"), tuple(s.strip() for s in label(source, "Units").split(","))
        metre = {"metre", "meter"}
        if types[0] == "cartesian" and len(types[1]) == 1 and types[1][0] in metre:
            axes = "cartesianMetres"
            radii = np.linalg.norm(src, axis=1)
        elif types[0] == "spherical" and len(types[1]) == 3 and types[1][:2] == ("degree", "degree") and types[1][2] in metre:
            axes = "sphericalDegreesMetres"
            radii = src[:, 2]
            require((np.abs(src[:, 1]) <= 90).all(), "invalid elevation")
        else:
            raise ValueError("unsupported source coordinates")
        require((radii > 0).all() and (np.abs(radii - radii[0]) <= max(1e-6, radii[0]*0.001)).all(), "expected a single measurement radius")
        rate = read(ds, "Data.SamplingRate", {("I",)})[0]
        require(label(ds.variables["Data.SamplingRate"], "Units") == "hertz" and 8000 <= rate <= 384000,
                "unsupported sample rate")
        delay = read(ds, "Data.Delay", {("I", "R"), ("M", "R")})
        require((delay >= 0).all() and (delay <= min(8192, rate * 0.1)).all(), "unsupported Data.Delay")
        require(label(ds.variables["Data.Delay"], "Units") in {"", "sample", "samples"}, "Data.Delay must be in samples")
        ir = read(ds, "Data.IR", {("M", "R", "N")})
        return dict(format="jacket-decoded-sofa-1", convention="SimpleFreeFieldHRIR", dataType="FIR",
                    license=str(getattr(ds, "License", "")), coordinates=axes, sourcePositions=src.tolist(),
                    listenerPosition=pos.tolist(), listenerView=view.tolist(), listenerUp=up.tolist(),
                    receiverPositions=receiver.tolist(), samplingRates=[float(rate)], samplingRateUnits="hertz",
                    ir=ir.tolist(), delaySamples=delay.tolist())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input")
    parser.add_argument("output")
    args = parser.parse_args()
    try:
        data = decode(args.input)
        with open(args.output, "x", encoding="utf-8") as stream:
            json.dump(data, stream, allow_nan=False, ensure_ascii=False, separators=(",", ":"))
    except (ValueError, OSError, RuntimeError) as e:
        parser.exit(1, f"SOFA reference: {e}\n")


if __name__ == "__main__":
    main()
