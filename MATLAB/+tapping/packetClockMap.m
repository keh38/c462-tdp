function M = packetClockMap(packetsCsv)
% PACKETCLOCKMAP -- PC time (Qpc, us) to sample number for one capture, from its .packets.csv
%
%   M = tapping.packetClockMap(packetsCsv)
%   s = M.sample(us)          % fractional sample(s) of the capture; NaN in a gap left by a step
%   us = M.us(s)              % the inverse: the PC time a capture sample falls on
%
%  A port of C462.Tapping's PacketClockMap (TapCalibrationAnalysis.cs), itself Carter's map_presses.py
%  ClockMap, so a controller press (its press_us in <trial>.taps.csv) lands on the data WAV exactly where
%  the HTS's calibration puts it.
%
%  The capture's packet table gives, for each packet, its first sample, its length, and the PC time the
%  capture thread read it. A packet can only be read after its last sample arrived, so the reads lie on or
%  above a line (the card's clock against the PC's, plus the card's delivery delay). The map is a line
%  along the lower edge of the reads: first through the earliest read in each 2 s window (a last window
%  under 1 s joins the one before), then refitted to the lowest 5% of all packets. A jump of more than
%  3 ms between windows' earliest reads is a time-base step; each side of a step gets its own intercept,
%  with one slope.
%
%  Fields: usPerSample, intercepts (one per segment), starts (each segment's first sample, from 0),
%  steps ([sample, ms] per step), sample and us (function handles). Samples count from 0, as in the capture
%  (sample k is at time k/fs in the WAV).

Rate = 48000;
WindowS = 2.0; StepMs = 3.0; EarlyMs = 0.5; EnvelopePct = 5; EnvelopeRounds = 5;
Us = 1e6 / Rate;

P = readCsv(packetsCsv);
first = P.first_sample(:);
endS  = first + P.frames(:);
read  = P.read_us(:);
n = numel(first);
behind = read - endS * Us;

windowSamples = WindowS * Rate;
win = floor(endS / windowSamples);
if win(n) > 0 && endS(n) - win(n) * windowSamples < windowSamples / 2
    win(win == win(n)) = win(n) - 1;          % a short last window joins the one before
end
windows = unique(win);
pick = zeros(numel(windows), 1);
for j = 1:numel(windows)
    idx = find(win == windows(j));
    [~, b] = min(behind(idx));                % first of equal minima, as the C#
    pick(j) = idx(b);
end
jumps = find(abs(diff(behind(pick))) > StepMs * 1000);   % jump after window jumps(k)
pickSeg = arrayfun(@(i) sum(jumps < i), (1:numel(pick))');
[slope, icpt] = fitLines(endS(pick), read(pick), pickSeg, numel(jumps) + 1);

starts = 0;
early = -EarlyMs * 1000;
for k = 1:numel(jumps)
    j = jumps(k);
    lo = find(win == windows(j), 1, 'first');
    hi = find(win == windows(j + 1), 1, 'last');
    i = (lo:hi)';
    resOld = read(i) - (icpt(k) + slope * endS(i));
    resNew = read(i) - (icpt(k + 1) + slope * endS(i));
    isNew = resOld < early | (~(resNew < early) & resNew < resOld);
    m = numel(i);
    bad = arrayfun(@(c) sum(isNew(1:c)) + sum(~isNew(c+1:m)), (0:m)');
    [~, b] = min(bad);                        % first of equal minima
    starts(end + 1) = first(min(lo + b - 1, n)); %#ok<AGROW>
end

% refine on the lower edge of all packets
seg = arrayfun(@(f) sum(starts <= f) - 1, first);
for r = 1:EnvelopeRounds
    res = read - (icpt(seg + 1) + slope * endS);
    cut = percentileLinear(res, EnvelopePct);
    keep = res <= cut;
    [slope, icpt] = fitLines(endS(keep), read(keep), seg(keep), numel(icpt));
end

steps = zeros(numel(starts) - 1, 2);
for k = 1:numel(starts) - 1
    steps(k, :) = [starts(k + 1), (icpt(k) - icpt(k + 1)) / 1000];
end

M = struct('usPerSample', slope, 'intercepts', icpt(:)', 'starts', starts(:)', 'steps', steps);
M.sample = @(us) mapSample(M, us);
M.us = @(s) mapUs(M, s);
end


function us = mapUs(M, s)
% The PC time a sample falls on, by its segment's line.
icpt = M.intercepts(:);
k = max(1, arrayfun(@(x) sum(M.starts <= x), s(:)));
us = reshape(icpt(k) + M.usPerSample * s(:), size(s));
end


function s = mapSample(M, us)
% The sample a PC time falls on; NaN in a gap left by a step (the later side wins an overlap).
s = nan(size(us));
K = numel(M.intercepts);
for k = 1:K
    sk = (us - M.intercepts(k)) / M.usPerSample;
    if k < K
        in = sk >= M.starts(k) & sk < M.starts(k + 1);
    else
        in = sk >= M.starts(k);
    end
    s(in) = sk(in);
end
end


function [slope, icpt] = fitLines(x, y, seg, segments)
% Least squares with one slope and an intercept per segment (seg counts from 0).
mx = zeros(segments, 1); my = mx;
for g = 1:segments
    in = seg == g - 1;
    if ~any(in), error('packetClockMap:segment', 'a clock-map segment has no packets to fit'); end
    mx(g) = mean(x(in)); my(g) = mean(y(in));
end
dx = x - mx(seg + 1);
slope = sum(dx .* (y - my(seg + 1))) / sum(dx .^ 2);
icpt = my - slope * mx;
end


function v = percentileLinear(x, q)
% numpy's percentile (linear interpolation).
s = sort(x(:));
pos = (numel(s) - 1) * q / 100;
lo = floor(pos);
if lo + 1 < numel(s)
    v = s(lo + 1) + (s(lo + 2) - s(lo + 1)) * (pos - lo);
else
    v = s(lo + 1);
end
end


function T = readCsv(path)
% A numeric CSV with a header row, as a struct of column vectors (MATLAB and Octave).
fid = fopen(path, 'r');
if fid < 0, error('packetClockMap:file', 'Cannot open %s', path); end
c = onCleanup(@() fclose(fid));
names = strsplit(strtrim(fgetl(fid)), ',');
data = textscan(fid, repmat('%f', 1, numel(names)), 'Delimiter', ',', 'CollectOutput', true);
data = data{1};
T = struct();
for k = 1:numel(names)
    T.(names{k}) = data(:, k);
end
end
