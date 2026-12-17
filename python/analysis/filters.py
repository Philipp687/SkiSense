"""Causal six-axis references. Each invocation is one contiguous segment."""
import numpy as np
from scipy.spatial.transform import Rotation as R
from vqf import VQF


def skew(x):
    a,b,c = x
    return np.array([[0,-c,b],[c,0,-a],[-b,a,0]])


def madgwick(q, gyr, acc, dt, beta=.025):
    w,x,y,z = q
    a,b,c = gyr
    dq = .5*np.array([-x*a-y*b-z*c,w*a+y*c-z*b,w*b+z*a-x*c,w*c+x*b-y*a])
    n = np.linalg.norm(acc)
    if n > 1e-6 and beta:
        f = np.array([2*(x*z-w*y),2*(w*x+y*z),1-2*(x*x+y*y)])-acc/n
        jt = np.array([[-2*y,2*x,0],[2*z,2*w,-4*x],[-2*w,2*z,-4*y],[2*x,2*y,0]])
        d = jt@f
        # Reject large norm departures and direction innovations.
        weight = np.clip(1-abs(n-9.80665)/1.5,0,1)*np.clip(1-np.linalg.norm(f)/.25,0,1)
        dq -= beta*weight*d/max(1e-9,np.linalg.norm(d))
    q = q + dq*dt
    return q/np.linalg.norm(q)


def eskf(t, acc, gyr):
    # Right-local orientation error and residual gyro bias.
    r, bias = R.identity(), np.zeros(3)
    P = np.diag([.01]*3+[1e-5]*3)
    I = np.eye(6)
    out = []
    for dt,a,w in zip(np.diff(t,prepend=t[0]),acc,gyr):
        u = w-bias
        r = r*R.from_rotvec(u*dt)
        F = I.copy()
        F[:3,:3] -= skew(u)*dt
        F[:3,3:] = -np.eye(3)*dt
        P = F@P@F.T + np.diag([.002**2]*3+[.00005**2]*3)*dt
        h = r.inv().apply([0,0,1])
        n = np.linalg.norm(a)
        if abs(n-9.80665)<.6 and np.linalg.norm(a/n-h)<.12:
            H = np.c_[skew(h), np.zeros((3,3))]
            V = np.eye(3)*(.014+abs(n-9.80665)*.3)**2
            K = np.linalg.solve(H@P@H.T+V,H@P).T
            d = K@(a/n-h)
            r = r*R.from_rotvec(d[:3])
            bias += d[3:]
            A = I-K@H
            P = A@P@A.T+K@V@K.T
            J = I.copy()
            J[:3,:3] -= .5*skew(d[:3])
            P = J@P@J.T
        out.append(r.as_quat())
    return R.from_quat(out)


def compare(t, a, w):
    if len(t)<2 or np.any(np.diff(t)<=0) or np.max(np.diff(t))>.012:
        raise ValueError('split gaps first')
    result = {}
    for name,beta in [('gyro',0),('adaptive',.025)]:
        q = np.array([1.,0,0,0])
        qs = [q]
        for dt,acc,gyr in zip(np.diff(t),a[1:],w[1:]):
            q = madgwick(q,gyr,acc,dt,beta)
            qs.append(q)
        result[name] = R.from_quat(np.array(qs)[:,[1,2,3,0]])
    # The upstream VQF API has fixed sampling periods. Resample within segment.
    grid = np.linspace(t[0],t[-1],len(t))
    def regular(v):
        return np.ascontiguousarray(np.array([np.interp(grid,t,x) for x in v.T]).T)
    q = VQF(grid[1]-grid[0]).updateBatch(regular(w),regular(a))['quat6D']
    from scipy.spatial.transform import Slerp
    result['vqf'] = Slerp(grid,R.from_quat(q[:,[1,2,3,0]]))(t)
    result['eskf'] = eskf(t,a,w)
    return result


def error(truth, estimate):
    d = (estimate.as_euler('ZYX',degrees=True)[:,2]-truth.as_euler('ZYX',degrees=True)[:,2]+180)%360-180
    return np.round([d.mean(),np.mean(d*d)**.5,np.percentile(abs(d),95),abs(d).max()],4)
