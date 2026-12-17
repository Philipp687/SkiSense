function truth = rollCase()
t = (0:1/208:12)';
roll = deg2rad(30)*sin(pi*t/2);
wx = deg2rad(30)*pi/2*cos(pi*t/2);
ay = 9.80665*sin(roll);
az = 9.80665*cos(roll);
truth = table(t,roll,wx,ay,az);
end
