"""Process SkiSense exports. Run python -m python.analysis.replay /path/to/export."""
import csv
import json
from pathlib import Path
import sys
import numpy as np
from algorithms.biomechanics.features import features, band_rms
from algorithms.classification.rules import classify
from algorithms.turn_detection.rhythm import summarize
from python.analysis.filters import compare

FIELDS = 'ax_m_s2 ay_m_s2 az_m_s2 gx_rad_s gy_rad_s gz_rad_s'.split()


def replay(folder):
    result = json.loads((folder/'analysis.json').read_text())
    metadata = json.loads((folder/'metadata.json').read_text())
    source = 'synthetic' if result['summary']['demo'] else 'measured'
    if (metadata['recording']['id'] != result['summary']['id'] or
            metadata['recording']['source'] != (2 if source == 'synthetic' else 1)):
        raise ValueError('inconsistent session metadata')
    epochs = {e['device']['epoch']['id'] for e in metadata['events'] if 'device' in e}
    boundary = {'left':0,'right':0}
    print('rhythm',summarize(result['turns']))
    segments = {'left':[], 'right':[]}
    with (folder/'samples.csv').open() as f:
        start = None
        for row in csv.DictReader(f):
            if row['kind']=='gap':
                if row['side'] in boundary:
                    boundary[row['side']] += 1
                continue
            if row['source'] != source or row['epoch'] not in epochs:
                raise ValueError('CSV does not match the session or is redacted')
            if row['kind']!='sample':
                continue
            if start is None:
                start = float(row['received_seconds'])
            if (not row['estimated_host_seconds'] or row['saturated']!='0'
                    or int(row['calibration_bits'])&7 != 7 or int(row['errors'])&1
                    or any(not row[k] for k in FIELDS)):
                continue
            t = float(row['estimated_host_seconds'])-start
            seq = int(row['sequence'])
            key = row['epoch'],row['calibration_revision'],boundary[row['side']]
            side = segments[row['side']]
            if not side or side[-1][0]!=key or seq != (side[-1][1]+1)%2**32 or not 0<t-side[-1][2][-1][0]<.009:
                side.append([key,seq,[],row['hardware_id']])
            side[-1][1] = seq
            side[-1][2].append([t,float(row['device_us_extended'])*1e-6]+[float(row[k]) for k in FIELDS])
    matrices = result['config']['mounts']
    if isinstance(matrices,list):
        matrices = dict(zip(map(str,matrices[::2]),matrices[1::2]))
    blocks = {}
    for side,parts in segments.items():
        blocks[side] = []
        for _,_,rows,device in parts:
            if len(rows)<64 or device not in matrices:
                continue
            m = np.array([matrices[device][k] for k in ['forward','left','up']])
            x = np.array(rows)
            a,w = x[:,2:5]@m.T,x[:,5:]@m.T
            blocks[side].append((x[:,0],np.c_[a,w],x[:,1]))
            # Compare only segments with a quiet, level reference.
            if np.max(np.linalg.norm(w[:64],axis=1))<.05 and np.linalg.norm(a[:64].mean(axis=0)-[0,0,9.80665])<.4:
                estimates = compare(x[:,0],a,w)
                print(side,len(rows),'RMS roll disagreement vs adaptive (deg)')
                ref = estimates['adaptive'].as_euler('ZYX',degrees=True)[:,2]
                for name,r in estimates.items():
                    delta = (r.as_euler('ZYX',degrees=True)[:,2]-ref+180)%360-180
                    print(name,round(np.mean(delta**2)**.5,4))
    for turn in result['turns']:
        lo,hi = turn['start'],turn['end']
        frames = [f for f in result['frames'] if lo<=f['time']<=hi]
        if len(frames)<3 or max(np.diff([f['time'] for f in frames]))>.04:
            continue
        t = np.arange(frames[0]['time'],frames[-1]['time'],1/208)
        pair, bands = [], []
        for parts in blocks.values():
            for ts,values,device_time in parts:
                if ts[0]<=t[0] and ts[-1]>=t[-1]:
                    mask = (ts>=lo)&(ts<=hi)
                    if sum(mask)<64:
                        continue
                    bands.append(band_rms(device_time[mask],np.linalg.norm(values[mask,:3],axis=1)))
                    pair.append(np.array([np.interp(t,ts,v) for v in values.T]).T)
                    break
        if len(pair)!=2 or len(t)<64:
            continue
        bank, pitch = [], []
        for side in ['left','right']:
            poses = [f[side] for f in frames]
            w,x,y,z = np.array([[p[k] for k in 'wxyz'] for p in poses]).T
            angles = np.rad2deg(np.arctan2(2*(w*x+y*z),1-2*(x*x+y*y)))
            p = np.rad2deg(np.arcsin(np.clip(2*(w*y-z*x),-1,1)))
            pitch.append(np.interp(t,[f['time'] for f in frames],p))
            bank.append(np.interp(t,[f['time'] for f in frames],angles))
        info = features(t,*pair,np.array(bank).T,np.full(len(t),turn['relativeAngle']),np.array(pitch).T,np.mean(bands))
        print(turn['id'],classify(info),round(info['vibration_rms'],3),'m/s² band RMS')
        yield dict(session_id=result['summary']['id'],turn=turn['id'],source=source,
                   start_s=lo,apex_s=turn['apex'],end_s=hi,**info)


if __name__ == '__main__':
    rows = list(replay(Path(sys.argv[1])))
    if len(sys.argv)>2 and rows:
        with open(sys.argv[2],'x') as out:
            writer = csv.DictWriter(out,fieldnames=rows[0])
            writer.writeheader()
            writer.writerows(rows)
