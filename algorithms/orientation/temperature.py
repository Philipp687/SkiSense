import numpy as np


def bias_at(temperature, observations):
    """Only independent, verified stationary windows (°C, wx, wy, wz) in rad/s.
    Require repeated coverage in at least three bins. Never extrapolate."""
    data = np.asarray(observations,dtype=float)
    if len(data)<6 or not np.all(np.isfinite(data)):
        return None
    t = data[:,0]
    _, counts = np.unique(np.floor(t/2),return_counts=True)
    if sum(counts>=2)<3 or np.ptp(t)<5 or not t.min()<=temperature<=t.max():
        return None
    design = np.c_[np.ones(len(t)),t-t.mean()]
    coeff = np.linalg.lstsq(design,data[:,1:],rcond=None)[0]
    if np.max(abs(design@coeff-data[:,1:]))>.003:
        return None
    return np.array([1,temperature-t.mean()])@coeff
