"""Check plumbing with deliberately artificial values. No validation claim."""
from python.analysis.training import dataset, evaluate, FIELDS, CLASSES


def main():
    features = []
    labels = []
    for group in ('train','validation','test'):
        for i in range(18):
            row = dict(session_id=group,turn=i)
            features.append(dict(row,source="measured",start_s=2*i,apex_s=2*i+1,end_s=2*i+2,**{k:i%3+i/100 for k in FIELDS}))
            labels.append(dict(row, participant_group=group,split=group,video_id=group,
                               start_s=2*i,apex_s=2*i+1,end_s=2*i+2,style=CLASSES[i%3],
                               clock_offset_s=1,drift_ppm=0,video_time_s=2*i,session_time_s=2*i+1))
    outcome = evaluate(dataset(features,labels))
    assert len(outcome['validation'])==3
    try:
        dataset(features[:-1]+[dict(features[-1],source="synthetic")],labels)
    except ValueError:
        pass
    else:
        raise AssertionError("synthetic run in holdout")
    for changes in (dict(start_s=1034,apex_s=1035,end_s=1036),dict(participant_group='train'),dict(session_time_s=0),dict(video_id='train')):
        try:
            dataset(features,labels[:-1]+[dict(labels[-1],**changes)])
        except ValueError:
            continue
        raise AssertionError('unsafe dataset admitted')
    print('PASS synthetic training smoke, three estimators, participant/video leakage and offset rejection')


if __name__ == '__main__':
    main()
