"""Generate a local two-direction SOFA and a negative-unit control."""
from pathlib import Path
import sys

from netCDF4 import Dataset


def fixture(path, delay_units):
    with Dataset(path, "w", format="NETCDF4") as data:
        for d, n in {"M": 2, "N": 4, "R": 2, "I": 1, "C": 3, "E": 1}.items():
            data.createDimension(d, n)
        data.setncatts(dict(Conventions="SOFA", SOFAConventions="SimpleFreeFieldHRIR",
                           SOFAConventionsVersion="1.0", DataType="FIR", RoomType="free field",
                           License="Synthetic test fixture"))
        def var(key, dims, values, **attrs):
            item = data.createVariable(key, "f8", dims, fill_value=False)
            item.setncatts(attrs)
            item[:] = values
        xyz = dict(Type="cartesian", Units="metre")
        var("ListenerPosition", ("I", "C"), [[0, 0, 0]], **xyz)
        var("ListenerView", ("I", "C"), [[1, 0, 0]], **xyz)
        var("ListenerUp", ("I", "C"), [[0, 0, 1]])
        var("ReceiverPosition", ("R", "C", "I"), [[[0], [-0.09], [0]], [[0], [0.09], [0]]], **xyz)
        var("EmitterPosition", ("E", "C", "I"), [[[0], [0], [0]]], **xyz)
        var("SourcePosition", ("M", "C"), [[30, 0, 1], [-30, 0, 1]],
            Type="spherical", Units="degree, degree, metre")
        var("Data.SamplingRate", ("I",), [48000], Units="hertz")
        var("Data.Delay", ("M", "R"), [[0.5, 2], [2, 0.5]], Units=delay_units)
        var("Data.IR", ("M", "R", "N"), [[[0.4, 0, 0, 0], [1, 0, 0, 0]],
                                          [[1, 0, 0, 0], [0.4, 0, 0, 0]]])


target = Path(sys.argv[1])
fixture(target / "valid.sofa", "samples")
fixture(target / "invalid.sofa", "seconds")
