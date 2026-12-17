function checkSkiSense(csvPath)
root = fileparts(fileparts(mfilename('fullpath')));
addpath(fullfile(root,'calibration'),fullfile(root,'simulation'))
g = 9.80665;
b = [0.1 -0.07 0.02];
s = [1.01 0.99 1.02];
M = g*kron(eye(3),[1;-1])./s+b;
[bh,sh] = sixFace(M,g/sqrt(3)./s+b);
assert(norm(bh-b)<1e-10 && norm(sh-s)<1e-10)
r = rollCase();
assert(max(abs(atan2(r.ay,r.az)-r.roll))<1e-10)
assert(max(abs(cumtrapz(r.t,r.wx)-r.roll))<1e-4)
if nargin>0
    opts = detectImportOptions(csvPath);
    opts = setvartype(opts,{'hardware_id','epoch','host_clock_id'},'string');
    raw = readtable(csvPath,opts);
    samples = raw(string(raw.kind)=="sample",:);
    disp(groupsummary(samples,{'source','side','epoch'}))
    assert(all(abs(samples.ax_counts)<=32768))
end
end
