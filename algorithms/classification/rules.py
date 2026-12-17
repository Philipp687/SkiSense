"""Experimental motion labels. Never interpret these rules as grip probabilities."""


def classify(f):
    if f["roll_rate"] < 2 and f["yaw_rate"] < 2 and f["dynamic_rms"] < .12:
        return "quiet (stationary or constant motion)"
    if f["peak"] < 8 and f["yaw_rate"] < 5:
        return "straight-like"
    if f["duration"] < .42 or f["peak"] < 12:
        return "uncertain"
    coordinated = f["roll_difference"] < 6 and abs(f["apex_lag"]) < .12 and f["steering"] < 10
    smooth = f["angular_rms"] < 220 and f["vibration_rms"] < .8
    style = "carve-like" if coordinated and smooth else "skid-like" if f["steering"] > 18 else "mixed"
    return ("short" if f["duration"] < 1.6 else "long")+" "+style
