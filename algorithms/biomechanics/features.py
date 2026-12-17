"""Turn-level motion descriptors on synchronized, gap-free SI samples."""
import numpy as np


def band_rms(t, x, low=20., high=80.):
    """Hann-windowed FFT, one-sided Parseval scaling and window energy correction."""
    t = np.asarray(t)
    if len(t)<64 or not np.all(np.diff(t)>0) or np.max(np.diff(t)) > .009:
        raise ValueError('need continuous raw-rate samples')
    grid = np.linspace(t[0],t[-1],len(t))
    freq = np.fft.rfftfreq(len(grid),grid[1]-grid[0])
    if freq[-1] <= high:
        raise ValueError('band outside Nyquist limit')
    y = np.interp(grid,t,x)
    win = np.hanning(len(t))
    spectrum = np.fft.rfft((y-y.mean())*win)
    power = abs(spectrum[(freq>=low)&(freq<=high)])**2
    return np.sqrt(2*power.sum()/(len(t)*np.sum(win**2)))


def features(t, left, right, angles, relative_angle, pitch, vibration):
    # N x 6, columns ax ay az gx gy gz. angles N x 2 roll degrees.
    t = np.asarray(t)
    for x in (t,left,right,angles,relative_angle):
        if not np.all(np.isfinite(x)) or len(x) != len(t):
            raise ValueError('missing or unmatched samples')
    a = np.linalg.norm(np.stack([left[:,:3],right[:,:3]]),axis=2)
    rates = np.rad2deg(np.stack([left[:,3:],right[:,3:]]))
    roll = np.deg2rad(angles.T)
    cosine = np.cos(np.deg2rad(pitch.T))
    if np.min(cosine) < .2:
        raise ValueError('heading singularity')
    rates[:,:,2] = (rates[:,:,1]*np.sin(roll)+rates[:,:,2]*np.cos(roll))/cosine
    mean = rates.mean(axis=0)
    peak_times = t[np.argmax(abs(angles),axis=0)]
    return dict(duration=t[-1]-t[0], roll_rate=np.mean(abs(mean[:,0])),
                yaw_rate=np.mean(abs(mean[:,2])), peak=np.max(abs(angles)),
                relative_angle=np.mean(relative_angle),roll_difference=np.mean(abs(angles[:,1]-angles[:,0])),
                lateral=np.mean(abs(left[:,1]+right[:,1]))/2,
                apex_lag=peak_times[1]-peak_times[0],
                steering=np.mean(abs(rates[0,:,2]-rates[1,:,2])),
                angular_rms=np.sqrt(np.mean(np.gradient(mean[:,0],t)**2)),
                vibration_rms=vibration,yaw_sd=np.std(mean[:,2]),
                rate_mismatch=np.sqrt(np.mean((rates[0,:,0]-rates[1,:,0])**2)),
                peak_specific_force=np.max(a),dynamic_rms=np.sqrt(np.mean((a-9.80665)**2)),
                motion_asymmetry=np.mean(a[1]-a[0]))
