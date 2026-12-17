import unittest
import numpy as np
from algorithms.biomechanics.features import band_rms
from algorithms.orientation.temperature import bias_at
from algorithms.turn_detection.rhythm import summarize


class Metrics(unittest.TestCase):
    def test_spectrum(self):
        t = np.arange(416)/208
        self.assertAlmostEqual(band_rms(t, 3*np.sin(2*np.pi*37*t)),3/np.sqrt(2),places=4)
        with self.assertRaises(ValueError):
            band_rms(np.delete(t,110),np.ones(415))

    def test_temperature(self):
        data = [[t,t*.001,.003,-.002] for t in (2,3,6,7,10,11)]
        self.assertIsNone(bias_at(15,data))
        self.assertIsNone(bias_at(6,data[:3]))
        np.testing.assert_allclose(bias_at(6,data),[.006,.003,-.002])

    def test_rhythm(self):
        turns = [dict(direction=s,peak=p,start=i*2,end=i*2+2)
                 for i,(s,p) in enumerate([('Left',30),('Right',33)])]
        self.assertEqual(summarize(turns)['left_minus_right_peak_deg'],-3)


if __name__ == '__main__':
    unittest.main()
