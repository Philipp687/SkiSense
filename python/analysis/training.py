"""Offline video-labelled experiments. No probabilities or app model are emitted."""
import argparse
import csv
import json
from pathlib import Path
import numpy as np

FIELDS = ('duration', 'roll_rate', 'yaw_rate', 'peak', 'relative_angle', 'roll_difference',
          'lateral', 'apex_lag', 'steering', 'angular_rms', 'vibration_rms', 'yaw_sd',
          'rate_mismatch', 'peak_specific_force', 'dynamic_rms', 'motion_asymmetry')
CLASSES = ('carved', 'skidded', 'mixed')


def dataset(features, labels):
    """Use one adjudicated label per turn and preassigned participant-disjoint splits."""
    data, windows = {}, {}
    for row in features:
        key = (row['session_id'], int(row['turn']))
        if key in data:
            raise ValueError('duplicate feature row')
        if row.get('source') != 'measured':
            raise ValueError('only measured sessions are eligible for training')
        window = np.array([float(row[k]) for k in ('start_s','apex_s','end_s')])
        if not np.all(np.isfinite(window)) or not np.all(np.diff(window)>0):
            raise ValueError('invalid feature interval')
        windows[key] = window
        data[key] = [float(row[k]) for k in FIELDS]
    splits = {name: [] for name in ('train', 'validation', 'test')}
    owners = {}
    used = set()
    for row in labels:
        if row['style'] == 'uncertain':
            continue
        key = (row['session_id'], int(row['turn']))
        if key in used or key not in data:
            raise ValueError('nonunique or unmatched video label')
        used.add(key)
        group, split = row['participant_group'], row['split']
        for field in ('participant_group', 'session_id', 'video_id'):
            value = row[field].strip()
            if not value or owners.setdefault((field, value), split) != split:
                raise ValueError('missing group or split leakage')
        if not group or split not in splits or row['style'] not in CLASSES:
            raise ValueError('invalid label')
        times = [float(row[k]) for k in ('start_s', 'apex_s', 'end_s')]
        mapped = float(row['clock_offset_s'])+float(row['video_time_s'])*(1+float(row['drift_ppm'])*1e-6)
        anchor = float(row['session_time_s'])
        if not np.all(np.isfinite(times+[mapped,anchor]+data[key])) or not times[0]<times[1]<times[2]:
            raise ValueError('invalid motion or annotation')
        if np.max(abs(windows[key]-times)) > .2:
            raise ValueError('annotation does not match extracted turn within 200 ms')
        if abs(mapped-anchor)>.05:
            raise ValueError('video alignment residual above 50 ms')
        splits[split].append((data[key],CLASSES.index(row['style'])))
    if not all(splits.values()) or set(y for _,y in splits['train']) != set(range(len(CLASSES))):
        raise ValueError('need all three training classes and nonempty holdouts')
    return {name:(np.asarray([x for x,_ in rows]),np.asarray([y for _,y in rows]))
            for name,rows in splits.items()}


def evaluate(splits):
    from sklearn.ensemble import RandomForestClassifier, GradientBoostingClassifier
    from sklearn.metrics import f1_score, confusion_matrix
    from xgboost import XGBClassifier
    candidates = {
        'random_forest': RandomForestClassifier(n_estimators=100,random_state=42,n_jobs=1),
        'gradient_boosting': GradientBoostingClassifier(random_state=42),
        'xgboost': XGBClassifier(n_estimators=100,random_state=42,n_jobs=1),
    }
    def score(model, split):
        x,y = splits[split]
        predictions = model.predict(x)
        return dict(macro_f1=float(f1_score(y,predictions,labels=[0,1,2],average='macro',zero_division=0)),
                    confusion=confusion_matrix(y,predictions,labels=[0,1,2]).tolist())
    validation = {}
    for name,model in candidates.items():
        model.fit(*splits['train'])
        validation[name] = score(model,'validation')
    selected = max(validation,key=lambda name:validation[name]['macro_f1'])
    return dict(classes=CLASSES, validation=validation, selected=selected, test=score(candidates[selected],'test'))


def read(path):
    with Path(path).open(newline='',encoding='utf-8-sig') as f:
        yield from csv.DictReader(f)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('annotations')
    parser.add_argument('features',nargs='+')
    args = parser.parse_args()
    inputs = (r for file in args.features for r in read(file))
    print(json.dumps(evaluate(dataset(inputs,read(args.annotations))),indent=2))
