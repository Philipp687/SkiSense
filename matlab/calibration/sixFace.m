function [bias,scale] = sixFace(means,diagonal)
arguments
    means (6,3) double {mustBeFinite}
    diagonal (1,3) double {mustBeFinite}
end
g = 9.80665;
p = diag(means(1:2:end,:))';
m = diag(means(2:2:end,:))';
assert(all(p-m>1.7*g),"Invalid signed spans")
bias = (p+m)/2;
scale = 2*g./(p-m);
a = (diagonal-bias).*scale;
assert(norm(a-g/sqrt(3))<=0.4 && abs(norm(a)-g)<=0.2,"Diagonal failed")
end
