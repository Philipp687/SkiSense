import numpy as np


def summarize(turns):
    """Completed turns only. Inputs are turn dictionaries from analysis.json."""
    if not turns:
        return {}
    duration = [r["end"]-r["start"] for r in turns]
    if min(duration)<=0:
        raise ValueError("invalid turn")
    result = dict(mean_duration=np.mean(duration),active_turns_per_min=60/np.mean(duration))
    if len(duration)>1:
        result["duration_cv"] = np.std(duration)/np.mean(duration)
    groups = [[x["peak"] for x in turns if x["direction"]==d] for d in ("Left","Right")]
    if all(groups):
        result["left_minus_right_peak_deg"] = np.mean(groups[0])-np.mean(groups[1])
    return result
