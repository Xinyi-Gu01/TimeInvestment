function Stage3_ConfidenceToneCloud

global BpodSystem

%% Setup HiFi Module
BpodSystem.assertModule('HiFi', 1);
H = BpodHiFi(BpodSystem.ModuleUSB.HiFi1);

%% Define Parameters
S = BpodSystem.ProtocolSettings;
if isempty(fieldnames(S))
    % Sound & Reward
    S.GUI.SoundAttenuation_dB = 0;
    S.GUI.RewardVolume = 30;        % uL
    S.GUI.SoundDuration = 0.385;    % s
    
    % Center Fixation & Choice Timing
    S.GUI.CueDelay = 0.1;           % s (100 ms wait before sound)
    S.GUI.CenterGrace = 0.05;       % s (Grace for brief center withdrawals)
    S.GUI.ResponseTime = 5;         % s (Time to poke Left/Right)
    S.GUI.EarlyWithdrawalDelay = 5; % s (1s noise + 4s silent timeout)
    
    % Time-Investment (Confidence) Parameters
    S.GUI.DelayMin = 0.1;           % s (Minimum reward delay)
    S.GUI.DelayTau = 1.0;           % s (Exponential time constant)
    S.GUI.DelayMax = 6.0;           % s (Truncation max delay)
    S.GUI.CatchTrialProb = 0.10;    % Fraction of trials with no reward (to measure correct wait time)
    S.GUI.RewardGrace = 0.3;        % s (Grace period for brief port-outs while waiting)
    S.GUI.MaxPortInTime = 15;       % s (Max time rat can wait in error/catch port)
    S.GUI.DrinkIdleTimer = 0.5;     % s (Time after leaving port to end drinking)
    
    % Stimulus Difficulty (Beta Distribution)
    S.GUI.TaskDiffAlpha = 0.5;
    S.GUI.TaskDiffBeta = 0.5;
    
    S.GUIPanels.Sound = {'SoundAttenuation_dB', 'SoundDuration', 'RewardVolume'};
    S.GUIPanels.Fixation = {'CueDelay', 'CenterGrace', 'ResponseTime', 'EarlyWithdrawalDelay'};
    S.GUIPanels.Confidence = {'DelayMin', 'DelayTau', 'DelayMax', 'CatchTrialProb', 'RewardGrace', 'MaxPortInTime', 'DrinkIdleTimer'};
    S.GUIPanels.Difficulty = {'TaskDiffAlpha', 'TaskDiffBeta'};
end

%% Initialize Trials & Data Arrays
maxTrials = 1000;
trialProbs = betarnd(S.GUI.TaskDiffAlpha, S.GUI.TaskDiffBeta, 1, maxTrials);
trialTypes = (trialProbs >= 0.5) + 1; % 1 = Left (Low), 2 = Right (High)

LastTaskDiffAlpha = S.GUI.TaskDiffAlpha;
LastTaskDiffBeta  = S.GUI.TaskDiffBeta;

BpodSystem.Data.TrialTypes = [];
BpodSystem.Data.Custom.HighToneProb = NaN(1, maxTrials);
BpodSystem.Data.Custom.Outcomes     = NaN(1, maxTrials); % 1=Rew, 2=Err, 3=NoDec, 4=EarlyW, 5=Abandoned/Catch
BpodSystem.Data.Custom.ChoiceLeft   = NaN(1, maxTrials);
BpodSystem.Data.Custom.RewardDelay  = NaN(1, maxTrials);
BpodSystem.Data.Custom.CatchTrial   = false(1, maxTrials);
BpodSystem.Data.Custom.WaitTime     = NaN(1, maxTrials); % Time invested before leaving port

TotalRewardAmount = 0;
PokeColors = getPokeColors;

BpodParameterGUI('init', S);
BpodNotebook('init');
outcomePlot = LiveOutcomePlot([1 2], {'Left', 'Right'}, trialTypes, 90);
outcomePlot.RewardStateNames = {'Reward'};
outcomePlot.PunishStateNames = {'PunishStart'};
PokesPlot('init', getStateColors, PokeColors);

%% Initialize Live Metrics Figure (5 Panels)
MetricsFig = figure('Name', 'Live Confidence & Psychometric Metrics', 'Position', [50, 100, 1550, 320], 'NumberTitle', 'off');
axRate  = subplot(1,5,1); hold(axRate, 'on');  title(axRate, 'Trial Rate'); xlabel(axRate, 'Time (min)'); ylabel(axRate, 'Trials');
axErr   = subplot(1,5,2); hold(axErr, 'on');   title(axErr, 'Outcomes'); ylabel(axErr, 'Count');
set(axErr, 'XTick', 1:5, 'XTickLabel', {'Rew', 'Err', 'NoDec', 'EarlyW', 'GiveUp'});
axBias  = subplot(1,5,3); hold(axBias, 'on');  title(axBias, 'Side Accuracy'); ylabel(axBias, '% Correct');
set(axBias, 'XTick', 1:2, 'XTickLabel', {'Left', 'Right'}, 'YLim', [0 110]);
axPsych = subplot(1,5,4); hold(axPsych, 'on'); title(axPsych, 'Psychometric Curve'); xlabel(axPsych, 'High Tone Prob'); ylabel(axPsych, '% Right');
set(axPsych, 'YLim', [0 100], 'XLim', [0 1]);
axConf  = subplot(1,5,5); hold(axConf, 'on');  title(axConf, 'Wait Time (Err & Catch)'); xlabel(axConf, 'Difficulty |p - 0.5|'); ylabel(axConf, 'Wait Time (s)');

%% Pre-Load Static Feedback Sounds (192 kHz)
sf = 192000;
H.SamplingRate = sf;
H.HeadphoneAmpEnabled = true;
H.HeadphoneAmpGain = 10;
H.DigitalAttenuation_dB = S.GUI.SoundAttenuation_dB;
H.SynthAmplitude = 0;
H.AMenvelope = 1/(sf*0.001):1/(sf*0.001):1;

% Slot 2 (P 1): White Noise for Early Withdrawal
errorSound = GenerateWhiteNoise(sf, 2.0, 1, 2);
H.load(2, errorSound);

% Slot 3 (P 2): Short 0.2 s Beep for EndWait (giving up waiting)
tBeep = (0:round(0.2*sf)-1) / sf;
beepSound = 0.5 * sin(2 * pi * 1000 * tBeep); % 1 kHz beep
H.load(3, beepSound);
H.push;

%% Main Trial Loop
for currentTrial = 1:maxTrials
    S = BpodParameterGUI('sync', S);
    H.DigitalAttenuation_dB = S.GUI.SoundAttenuation_dB;
    
    % Regenerate future trials if Beta parameters changed in GUI
    if S.GUI.TaskDiffAlpha ~= LastTaskDiffAlpha || S.GUI.TaskDiffBeta ~= LastTaskDiffBeta
        futureTrials = currentTrial:maxTrials;
        futureProbs = betarnd(S.GUI.TaskDiffAlpha, S.GUI.TaskDiffBeta, 1, length(futureTrials));
        trialProbs(futureTrials) = futureProbs;
        trialTypes(futureTrials) = (futureProbs >= 0.5) + 1;
        LastTaskDiffAlpha = S.GUI.TaskDiffAlpha;
        LastTaskDiffBeta  = S.GUI.TaskDiffBeta;
    end
    
    % Sample shifted, truncated exponential RewardDelay
    u = rand();
    rewardDelay = S.GUI.DelayMin - S.GUI.DelayTau * log(1 - u * (1 - exp(-(S.GUI.DelayMax - S.GUI.DelayMin) / S.GUI.DelayTau)));
    isCatch = (rand() < S.GUI.CatchTrialProb);
    
    tProb = trialProbs(currentTrial);
    BpodSystem.Data.Custom.HighToneProb(currentTrial) = tProb;
    BpodSystem.Data.Custom.RewardDelay(currentTrial)  = rewardDelay;
    BpodSystem.Data.Custom.CatchTrial(currentTrial)   = isCatch;
    
    % Generate & load Tone Cloud to Slot 1 (P 0)
    snd = GenerateCategoricalCloud(sf, S.GUI.SoundDuration, tProb);
    H.load(1, snd);
    H.push;
    
    LeftValveTime  = GetValveTimes(S.GUI.RewardVolume, 1);
    RightValveTime = GetValveTimes(S.GUI.RewardVolume, 3);
    
    sma = PrepareStateMachine(S, trialTypes(currentTrial), LeftValveTime, RightValveTime, rewardDelay, isCatch);
    SendStateMachine(sma);
    
    RawEvents = RunStateMachine;
    if ~isempty(fieldnames(RawEvents))
        BpodSystem.Data = AddTrialEvents(BpodSystem.Data, RawEvents);
        States = BpodSystem.Data.RawEvents.Trial{currentTrial}.States;
        
        % Log Outcomes & Waiting Time
        if ~isnan(States.Reward(1))
            BpodSystem.Data.Custom.Outcomes(currentTrial) = 1;
            TotalRewardAmount = TotalRewardAmount + S.GUI.RewardVolume;
            BpodSystem.Data.Custom.ChoiceLeft(currentTrial) = (trialTypes(currentTrial) == 1);
            
        elseif ~isnan(States.WaitForRewardStart(1))
            % Correct choice, but rat left early (or Catch trial)
            BpodSystem.Data.Custom.Outcomes(currentTrial) = 5;
            BpodSystem.Data.Custom.ChoiceLeft(currentTrial) = (trialTypes(currentTrial) == 1);
            if ~isnan(States.WaitForRewardGrace(1))
                BpodSystem.Data.Custom.WaitTime(currentTrial) = ...
                    States.WaitForRewardGrace(end, 1) - States.WaitForRewardStart(1, 1);
            elseif ~isnan(States.EndWait(1))
                BpodSystem.Data.Custom.WaitTime(currentTrial) = ...
                    States.EndWait(1, 1) - States.WaitForRewardStart(1, 1);
            end
            
        elseif ~isnan(States.PunishStart(1))
            % Error choice
            BpodSystem.Data.Custom.Outcomes(currentTrial) = 2;
            BpodSystem.Data.Custom.ChoiceLeft(currentTrial) = (trialTypes(currentTrial) == 2);
            if ~isnan(States.PunishGrace(1))
                BpodSystem.Data.Custom.WaitTime(currentTrial) = ...
                    States.PunishGrace(end, 1) - States.PunishStart(1, 1);
            elseif ~isnan(States.EndWait(1))
                BpodSystem.Data.Custom.WaitTime(currentTrial) = ...
                    States.EndWait(1, 1) - States.PunishStart(1, 1);
            end
            
        elseif ~isnan(States.NoDecision(1))
            BpodSystem.Data.Custom.Outcomes(currentTrial) = 3;
            
        elseif ~isnan(States.EarlyWithdrawalSound(1)) || ~isnan(States.EarlyWithdrawalWait(1))
            BpodSystem.Data.Custom.Outcomes(currentTrial) = 4;
        end
        
        BpodSystem.Data.TrialSettings(currentTrial) = S;
        BpodSystem.Data.TrialTypes(currentTrial)    = trialTypes(currentTrial);
        
        PokesPlot('update');
        outcomePlot.update(trialTypes, BpodSystem.Data);
        SaveBpodSessionData;
        
        %% Update Live Metrics Figure
        sgtitle(MetricsFig, sprintf('Trial: %d | Total Reward: %.1f uL', currentTrial, TotalRewardAmount), 'FontWeight', 'bold', 'FontSize', 14);
        
        % Panel 1: Trial Rate
        cla(axRate);
        TimeMin = (BpodSystem.Data.TrialStartTimestamp - BpodSystem.Data.TrialStartTimestamp(1)) / 60;
        plot(axRate, TimeMin, 1:currentTrial, 'k-', 'LineWidth', 1.5);
        
        % Panel 2: Outcomes
        cla(axErr);
        Outs = BpodSystem.Data.Custom.Outcomes(1:currentTrial);
        bar(axErr, 1:5, [sum(Outs==1), sum(Outs==2), sum(Outs==3), sum(Outs==4), sum(Outs==5)], 'FaceColor', [0.5 0.5 0.5]);
        
        % Panel 3: Side Accuracy
        cla(axBias);
        LeftTrials  = find(trialTypes(1:currentTrial) == 1 & ~isnan(BpodSystem.Data.Custom.ChoiceLeft(1:currentTrial)));
        RightTrials = find(trialTypes(1:currentTrial) == 2 & ~isnan(BpodSystem.Data.Custom.ChoiceLeft(1:currentTrial)));
        LeftAcc  = sum(BpodSystem.Data.Custom.ChoiceLeft(LeftTrials) == 1)  / max(1, length(LeftTrials))  * 100;
        RightAcc = sum(BpodSystem.Data.Custom.ChoiceLeft(RightTrials) == 0) / max(1, length(RightTrials)) * 100;
        b = bar(axBias, [1, 2], [LeftAcc, RightAcc]);
        b.FaceColor = 'flat'; b.CData(1,:) = PokeColors.L; b.CData(2,:) = PokeColors.R;
        text(axBias, 1, LeftAcc + 5, sprintf('%.1f%%', LeftAcc), 'HorizontalAlignment', 'center', 'FontWeight', 'bold');
        text(axBias, 2, RightAcc + 5, sprintf('%.1f%%', RightAcc), 'HorizontalAlignment', 'center', 'FontWeight', 'bold');
        
        % Panel 4: Psychometric Curve
        cla(axPsych);
        completed = find(~isnan(BpodSystem.Data.Custom.ChoiceLeft(1:currentTrial)));
        if ~isempty(completed)
            tProbs = BpodSystem.Data.Custom.HighToneProb(completed);
            tRight = (BpodSystem.Data.Custom.ChoiceLeft(completed) == 0);
            edges = 0.0:0.1:1.0; binCenters = edges(1:end-1) + 0.05;
            pctRight = NaN(1, length(binCenters));
            for i = 1:length(binCenters)
                if i == length(binCenters)
                    m = (tProbs >= edges(i)) & (tProbs <= edges(i+1));
                else
                    m = (tProbs >= edges(i)) & (tProbs < edges(i+1));
                end
                if sum(m) > 0, pctRight(i) = mean(tRight(m)) * 100; end
            end
            plot(axPsych, binCenters, pctRight, '-ko', 'LineWidth', 1.5, 'MarkerFaceColor', 'k');
            xline(axPsych, 0.5, 'r--'); yline(axPsych, 50, 'r--');
        end
        
        % Panel 5: Waiting Time vs. Evidence Strength (Confidence Readout)
        cla(axConf);
        validWait = find(~isnan(BpodSystem.Data.Custom.WaitTime(1:currentTrial)));
        if ~isempty(validWait)
            evStrength = abs(BpodSystem.Data.Custom.HighToneProb(validWait) - 0.5);
            wTimes     = BpodSystem.Data.Custom.WaitTime(validWait);
            isErr      = (BpodSystem.Data.Custom.Outcomes(validWait) == 2);
            isCatchCor = (BpodSystem.Data.Custom.Outcomes(validWait) == 5);
            
            wEdges = 0:0.1:0.5; wCenters = wEdges(1:end-1) + 0.05;
            meanErr = NaN(size(wCenters)); meanCor = NaN(size(wCenters));
            for i = 1:length(wCenters)
                m = (evStrength >= wEdges(i)) & (evStrength <= wEdges(i+1));
                if sum(m & isErr) > 0,      meanErr(i) = mean(wTimes(m & isErr)); end
                if sum(m & isCatchCor) > 0, meanCor(i) = mean(wTimes(m & isCatchCor)); end
            end
            plot(axConf, wCenters, meanCor, '-go', 'LineWidth', 1.5, 'DisplayName', 'Correct/Catch');
            plot(axConf, wCenters, meanErr, '-ro', 'LineWidth', 1.5, 'DisplayName', 'Error');
            legend(axConf, 'Location', 'northwest');
        end
    end
    
    HandlePauseCondition;
    if BpodSystem.Status.BeingUsed == 0
        BpodSystem.ProtocolSettings = S;
        SaveBpodProtocolSettings;
        [SessionPath, SessionName, ~] = fileparts(BpodSystem.Path.CurrentDataFile);
        saveas(MetricsFig, fullfile(SessionPath, [SessionName, '_Metrics.png']));
        savefig(MetricsFig, fullfile(SessionPath, [SessionName, '_Metrics.fig']));
        return;
    end
end

%% State Machine Assembly (Dual2AFC Time-Investment Structure)
function sma = PrepareStateMachine(S, TrialType, LeftValveTime, RightValveTime, RewardDelay, IsCatch)

if TrialType == 1 % LEFT TRIAL
    CorrectIn = 'Port1In'; CorrectOut = 'Port1Out';
    ErrorIn   = 'Port3In'; ErrorOut   = 'Port3Out';
    RewValve  = {'ValveState', 1};
    ValveTime = LeftValveTime;
else              % RIGHT TRIAL
    CorrectIn = 'Port3In'; CorrectOut = 'Port3Out';
    ErrorIn   = 'Port1In'; ErrorOut   = 'Port1Out';
    RewValve  = {'ValveState', 4};
    ValveTime = RightValveTime;
end

sma = NewStateMachine();

% Global Timer 1 = Reward Delay (or MaxPortInTime on Catch trials)
if IsCatch
    timer1Dur = S.GUI.MaxPortInTime;
    timer1EndState = 'EndWait';
else
    timer1Dur = RewardDelay;
    timer1EndState = 'Reward';
end
sma = SetGlobalTimer(sma, 'TimerID', 1, 'Duration', timer1Dur);
sma = SetGlobalTimer(sma, 'TimerID', 2, 'Duration', S.GUI.MaxPortInTime);

% 1. Center Initiation & Stimulus
sma = AddState(sma, 'Name', 'WaitForCenterPoke', ...
    'Timer', 0, ...
    'StateChangeConditions', {'Port2In', 'CueDelay'}, ...
    'OutputActions', {'PWM2', 255});

sma = AddState(sma, 'Name', 'CueDelay', ...
    'Timer', S.GUI.CueDelay, ...
    'StateChangeConditions', {'Port2Out', 'CenterGrace', 'Tup', 'PlayStimulus'}, ...
    'OutputActions', {'PWM2', 255});

sma = AddState(sma, 'Name', 'PlayStimulus', ...
    'Timer', S.GUI.SoundDuration, ...
    'StateChangeConditions', {'Port2Out', 'CenterGrace', 'Tup', 'WaitForChoice'}, ...
    'OutputActions', {'PWM2', 255, 'HiFi1', ['P' 0]});

sma = AddState(sma, 'Name', 'CenterGrace', ...
    'Timer', S.GUI.CenterGrace, ...
    'StateChangeConditions', {'Port2In', '>back', 'Tup', 'EarlyWithdrawalSound'}, ...
    'OutputActions', {});

% 2. Choice
sma = AddState(sma, 'Name', 'WaitForChoice', ...
    'Timer', S.GUI.ResponseTime, ...
    'StateChangeConditions', {CorrectIn, 'WaitForRewardStart', ErrorIn, 'PunishStart', 'Tup', 'NoDecision'}, ...
    'OutputActions', {'PWM1', 255, 'PWM3', 255});

% 3. Correct Branch (Wait for Reward)
sma = AddState(sma, 'Name', 'WaitForRewardStart', ...
    'Timer', 0, ...
    'StateChangeConditions', {'Tup', 'WaitForReward'}, ...
    'OutputActions', {'GlobalTimerTrig', 1});

sma = AddState(sma, 'Name', 'WaitForReward', ...
    'Timer', timer1Dur, ...
    'StateChangeConditions', {'Tup', timer1EndState, 'GlobalTimer1_End', timer1EndState, CorrectOut, 'WaitForRewardGrace'}, ...
    'OutputActions', {});

sma = AddState(sma, 'Name', 'WaitForRewardGrace', ...
    'Timer', S.GUI.RewardGrace, ...
    'StateChangeConditions', {'Tup', 'EndWait', 'GlobalTimer1_End', timer1EndState, CorrectIn, 'WaitForReward', ErrorIn, '>exit', 'Port2In', '>exit'}, ...
    'OutputActions', {});

sma = AddState(sma, 'Name', 'Reward', ...
    'Timer', ValveTime, ...
    'StateChangeConditions', {'Tup', 'Drinking'}, ...
    'OutputActions', RewValve);

sma = AddState(sma, 'Name', 'Drinking', ...
    'Timer', 15, ...
    'StateChangeConditions', {'Tup', '>exit', CorrectOut, 'DrinkingOff'}, ...
    'OutputActions', {});

sma = AddState(sma, 'Name', 'DrinkingOff', ...
    'Timer', S.GUI.DrinkIdleTimer, ...
    'StateChangeConditions', {'Tup', '>exit', CorrectIn, 'Drinking'}, ...
    'OutputActions', {});

% 4. Error Branch (Silent Waiting Until Rat Gives Up)
sma = AddState(sma, 'Name', 'PunishStart', ...
    'Timer', 0, ...
    'StateChangeConditions', {'Tup', 'StillWaiting'}, ...
    'OutputActions', {'GlobalTimerTrig', 2});

sma = AddState(sma, 'Name', 'StillWaiting', ...
    'Timer', S.GUI.MaxPortInTime, ...
    'StateChangeConditions', {'Tup', 'EndWait', 'GlobalTimer2_End', 'EndWait', ErrorOut, 'PunishGrace'}, ...
    'OutputActions', {});

sma = AddState(sma, 'Name', 'PunishGrace', ...
    'Timer', S.GUI.RewardGrace, ...
    'StateChangeConditions', {'Tup', 'EndWait', 'GlobalTimer2_End', 'EndWait', ErrorIn, 'StillWaiting', CorrectIn, '>exit', 'Port2In', '>exit'}, ...
    'OutputActions', {});

% 5. EndWait (Short Beep on Giving Up)
sma = AddState(sma, 'Name', 'EndWait', ...
    'Timer', 0.2, ...
    'StateChangeConditions', {'Tup', '>exit'}, ...
    'OutputActions', {'HiFi1', ['P' 2]});

% 6. Early Withdrawal (1s Noise + Remaining Silent Delay)
ewSoundDur  = min(1.0, S.GUI.EarlyWithdrawalDelay);
ewSilentDur = max(0, S.GUI.EarlyWithdrawalDelay - ewSoundDur);

sma = AddState(sma, 'Name', 'EarlyWithdrawalSound', ...
    'Timer', ewSoundDur, ...
    'StateChangeConditions', {'Tup', 'EarlyWithdrawalWait'}, ...
    'OutputActions', {'HiFi1', ['P' 1]});

sma = AddState(sma, 'Name', 'EarlyWithdrawalWait', ...
    'Timer', ewSilentDur, ...
    'StateChangeConditions', {'Tup', '>exit'}, ...
    'OutputActions', {'HiFi1', ['x' 1]});

sma = AddState(sma, 'Name', 'NoDecision', ...
    'Timer', 1, ...
    'StateChangeConditions', {'Tup', '>exit'}, ...
    'OutputActions', {});

%% Plotting Helpers
function state_colors = getStateColors
state_colors = struct( ...
    'WaitForCenterPoke',    [0.5 0.5 1], ...
    'CueDelay',             [0.8 0.8 0.8], ...
    'PlayStimulus',         [0.75 0.75 0], ...
    'CenterGrace',          [0.5 0.5 0.5], ...
    'WaitForChoice',        [0.5 1 1], ...
    'WaitForRewardStart',   [0.6 1 0.6], ...
    'WaitForReward',        [0.4 0.9 0.4], ...
    'WaitForRewardGrace',   [0.7 0.9 0.7], ...
    'Reward',               [0 1 0], ...
    'Drinking',             [0 0.8 0], ...
    'DrinkingOff',          [0 0.6 0], ...
    'PunishStart',          [1 0.6 0.6], ...
    'StillWaiting',         [1 0.3 0.3], ...
    'PunishGrace',          [1 0.7 0.7], ...
    'EndWait',              [0.6 0 0.6], ...
    'EarlyWithdrawalSound', [1 0.5 0], ...
    'EarlyWithdrawalWait',  [0.8 0.4 0], ...
    'NoDecision',           [0.5 0 0]);

function poke_colors = getPokeColors
poke_colors = struct('L', 0.6*[1 0.66 0], 'C', [0 0 0], 'R', 0.9*[1 0.66 0]);
