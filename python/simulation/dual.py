"""Deterministic 208 Hz rigid-body truth, sensor errors and v1 wire batches."""
from dataclasses import dataclass
import struct
import numpy as np
from scipy.spatial.transform import Rotation as R

G, HZ = 9.80665, 208
LSB = np.repeat([G*.000488, np.deg2rad(.07)], 3)
HEADER = struct.Struct('<BBBBIIhBB')
ROW = struct.Struct('<I6h')


def encode(side, boot, seq, temp, rows, flags=0, cal=3):
    return HEADER.pack(1, side, len(rows), flags, boot, seq & 0xffffffff, temp, cal, 0) + b''.join(
        ROW.pack(int(t) & 0xffffffff, *values) for t, values in rows)


def decode(data):
    if len(data) < 16:
        raise ValueError('short header')
    ver, side, n, errors, boot, seq, temp, cal, reserved = HEADER.unpack_from(data)
    if ver != 1 or side not in (1, 2) or not 1 <= n <= 10 or reserved or len(data) != 16+16*n:
        raise ValueError('invalid data')
    return [(side, boot, (seq+i) & 0xffffffff, t, values, temp, cal, errors)
            for i, (t, *values) in enumerate(ROW.iter_unpack(data[16:]))]


@dataclass
class Run:
    time: np.ndarray
    pose: R
    mount: R
    counts: np.ndarray
    temp: np.ndarray
    ticks: np.ndarray
    side: int

    def corrected(self):
        y = self.counts*LSB
        a = (y[:, :3]-[.09, -.12, .05])/[1.01, .99, 1.02]
        w = y[:, 3:]-[.003, -.005, .006]-(self.temp[:, None]-20)*[.0001, .0002, -.0003]
        return self.mount.apply(a), self.mount.apply(w)

    def packets(self, loss=0., missing=(), seed=10):
        rng = np.random.default_rng(seed+self.side)
        for i in range(0, len(self.time), 8):
            if i//8 in missing or rng.random() < loss:
                continue
            yield encode(self.side, 10+self.side, i, round((self.temp[i]-25)*256),
                         list(zip(self.ticks[i:i+8], self.counts[i:i+8])))


def simulate(side=1, seconds=24, period=4., amplitude=32., asymmetric=False,
             dynamic=True, stationary=False, seed=7, ppm=None, noise=1., vibration=.25):
    t = np.arange(round(seconds*HZ))/HZ
    lag = .07 if asymmetric and side == 2 else 0
    phase = 2*np.pi*np.maximum(0, t-3-lag)/period
    ramp = np.clip((t-3-lag)/.5, 0, 1)
    bend = np.zeros_like(t) if stationary else np.sin(phase)*ramp
    roll = np.deg2rad(amplitude*(.78 if lag else 1))*bend
    pitch = -.09*bend**2
    # Controlled yaw about world up. Forward velocity of a point with
    # constant speed implies inertial acceleration v * yawRate * left.
    yaw_rate = -.53*bend
    yaw = (np.cumsum(yaw_rate)-yaw_rate/2)/HZ
    pose = R.from_euler('ZYX', np.c_[yaw, pitch, roll])
    mount = R.from_euler('xyz', [12, -9, 87 if side == 1 else -43], degrees=True)
    attitude = pose*mount
    omega = (attitude[:-1].inv()*attitude[1:]).as_rotvec()*HZ
    omega = np.vstack([omega[0], (omega[:-1]+omega[1:])/2, omega[-1]])
    inertial = np.c_[-np.sin(yaw), np.cos(yaw), np.zeros_like(t)]*(yaw_rate*7*dynamic)[:, None]
    if not stationary:
        inertial[:, 2] += vibration*np.sin(2*np.pi*37*t)*ramp
    accel = attitude.inv().apply(inertial+[0, 0, G])
    temp = 20+.1*t
    y = np.c_[accel*[1.01, .99, 1.02]+[.09, -.12, .05],
              omega+[.003, -.005, .006]+(temp[:, None]-20)*[.0001, .0002, -.0003]]
    y += np.random.default_rng(seed+side).normal(size=y.shape)*noise*np.repeat([.022, .001], 3)
    counts = np.rint(y/LSB).clip(-32768, 32767).astype('<i2')
    rate = (45 if side == 1 else -36) if ppm is None else ppm
    ticks = np.rint(t*(1e6+rate)+4293000000+side*30000).astype(np.int64) % 2**32
    return Run(t, pose, mount, counts, temp, ticks, side)
