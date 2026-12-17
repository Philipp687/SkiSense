"""Run from repository root with .venv/bin/python -m python.testing.validate."""
from pathlib import Path
import unittest
import numpy as np
from python.simulation.dual import simulate, decode, encode, G
from python.analysis.filters import compare, error


class Validation(unittest.TestCase):
    def test_wire(self):
        blob = bytes.fromhex(Path("protocol/test_vectors/data.hex").read_text())
        self.assertEqual(blob, encode(1,0x12345678,42,-256,[(1000000,[-32768,32767,-1,0,1,-2])]))
        self.assertEqual(decode(blob)[0][4],[-32768,32767,-1,0,1,-2])
        for bad in [blob[:-1],bytes([2])+blob[1:],blob+b'x',blob[:2]+bytes(1)+blob[3:]]:
            with self.assertRaises(ValueError):
                decode(bad)

    def test_stream(self):
        for side in [1,2]:
            r = simulate(side,seconds=6)
            stream = [row for b in r.packets(missing={2}) for row in decode(b)]
            self.assertEqual(len(stream),len(r.time)-8)
            self.assertEqual(stream[16][2],24)
            self.assertTrue(np.any(np.diff(r.ticks)<0))
            np.testing.assert_array_equal(stream[16][4],r.counts[24])

    def test_frames(self):
        for side in [1,2]:
            r = simulate(side,seconds=4,stationary=True,noise=0)
            a,w = r.corrected()
            self.assertLess(np.linalg.norm(a[0]-[0,0,G]),.005)
            self.assertLess(np.max(np.linalg.norm(w,axis=1)),.002)

    def test_filters(self):
        for label, kwargs in [('static',dict(stationary=True)),('known',dict(dynamic=False)),
                              ('short',dict(period=2.2)),('long',dict(period=5.8,asymmetric=True))]:
            r = simulate(2,seconds=12,**kwargs)
            for name,est in compare(r.time,*r.corrected()).items():
                stats = error(r.pose,est)
                print(label,name,'roll bias/rmse/p95/max deg',*stats)
                self.assertTrue(np.isfinite(stats).all())
                if label=='static':
                    self.assertLess(stats[1],1)
                if name=='adaptive':
                    self.assertLess(stats[1],3)


if __name__ == '__main__':
    unittest.main()
