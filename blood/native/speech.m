#import "bridge.h"
#import <Speech/Speech.h>
#import <AVFoundation/AVFoundation.h>

static SFSpeechRecognizer *recognizer;
static SFSpeechAudioBufferRecognitionRequest *request;
static SFSpeechRecognitionTask *task;
static AVAudioEngine *engine;
static AVSpeechSynthesizer *voice;
static NSUInteger epoch;
static BOOL tapped, active;
// Only levels and durations cross into Blood. Audio stays in Apple's on-device recognizer.
static NSMutableArray<NSDictionary *> *levels;
static NSString *hypothesis;
static NSString *commandResult;
static NSUInteger commandSession;

static NSString *lastDraft;
static NSUInteger lastSession;
uint64_t TDDraftSession(NSString *text) {
    return [lastDraft isEqual:text] ? lastSession : 0;
}
NSDictionary *TDAudioNext(void) {
    if (!levels.count) return nil;
    NSDictionary *packet = levels.firstObject;
    [levels removeObjectAtIndex:0];
    return packet;
}
uint64_t TDAudioPacket(void) {
    return TDReply(TDAudioNext());
}

void TDQuiet(void) { [voice stopSpeakingAtBoundary:AVSpeechBoundaryImmediate]; }
void TDStopSpeech(void) {
    ++epoch;
    active = NO;
    levels = nil;
    hypothesis = nil;
    if (tapped) [engine.inputNode removeTapOnBus:0];
    tapped = NO;
    [engine stop];
    [request endAudio];
    [task cancel];
    engine = nil;
    task = nil;
    request = nil;
    recognizer = nil;
}
void tandem_end_dictation(uint64_t generation) {
    @autoreleasepool {
        if (generation != epoch || !active || !tapped) return;
        [engine.inputNode removeTapOnBus:0];
        tapped = NO;
        [engine stop];
        levels = nil;
        [request endAudio];
    }
}
void tandem_speak(const uint8_t *bytes, size_t length) {
    @autoreleasepool {
        TDQuiet();
        NSArray *sentences = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:length]
                                                             options:0 error:nil];
        if (![sentences isKindOfClass:NSArray.class] || active || TDStopped()) return;
        for (NSString *text in sentences) {
            if (![text isKindOfClass:NSString.class] || !text.length) continue;
            if (!voice) voice = [AVSpeechSynthesizer new];
            [voice speakUtterance:[AVSpeechUtterance speechUtteranceWithString:text]];
        }
    }
}

// Recognition edits a draft only. A final callback never submits a request.
void TDDictate(NSTextField *draft, NSTextField *status, NSButton *button, BOOL measure) {
    TDQuiet();
    if (active) {
        TDStopSpeech();
        button.title = @"Dictate";
        status.stringValue = @"Review your draft before submitting.";
        return;
    }
    if (![[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSMicrophoneUsageDescription"]) {
        status.stringValue = @"Run the app bundle to enable dictation.";
        return;
    }
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL allowed) {}];
        status.stringValue = @"After granting microphone access, click Dictate again.";
        return;
    }
    if (SFSpeechRecognizer.authorizationStatus == SFSpeechRecognizerAuthorizationStatusNotDetermined) {
        [SFSpeechRecognizer requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus state) {}];
        status.stringValue = @"After granting Speech Recognition, click Dictate again.";
        return;
    }
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized ||
        SFSpeechRecognizer.authorizationStatus != SFSpeechRecognizerAuthorizationStatusAuthorized) {
        status.stringValue = @"Microphone and Speech Recognition permission required.";
        return;
    }
    recognizer = [SFSpeechRecognizer new];
    if (!recognizer.available || !recognizer.supportsOnDeviceRecognition) {
        status.stringValue = @"On-device recognition unavailable for this locale.";
        return;
    }
    request = [SFSpeechAudioBufferRecognitionRequest new];
    request.requiresOnDeviceRecognition = YES;
    request.shouldReportPartialResults = YES;
    engine = [AVAudioEngine new];
    AVAudioInputNode *mic = engine.inputNode;
    AVAudioFormat *format = [mic outputFormatForBus:0];
    if (!format.channelCount || !format.sampleRate) {
        TDStopSpeech();
        status.stringValue = @"No microphone input available.";
        return;
    }
    lastDraft = nil;
    NSUInteger generation = ++epoch;
    if (measure) levels = [NSMutableArray array];
    NSString *prefix = draft.stringValue.length ? [draft.stringValue stringByAppendingString:@" "] : @"";
    SFSpeechAudioBufferRecognitionRequest *sink = request;
    [mic installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buf, AVAudioTime *when) {
        [sink appendAudioPCMBuffer:buf];
        if (!measure || !buf.frameLength || !buf.floatChannelData || buf.format.sampleRate <= 0) return;
        double maximum = 0;
        for (AVAudioChannelCount ch = 0; ch < buf.format.channelCount; ch++) {
            const float *samples = buf.floatChannelData[ch];
            double sum = 0;
            for (AVAudioFrameCount i = 0; i < buf.frameLength; ++i) {
                double sample = samples[i * buf.stride];
                sum += sample * sample;
            }
            maximum = fmax(maximum, sqrt(sum / buf.frameLength));
        }
        double duration = buf.frameLength / buf.format.sampleRate;
        if (!isfinite(maximum) || !isfinite(duration)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != epoch || !levels) return;
            if (levels.count >= 64) [levels removeObjectAtIndex:0];
            [levels addObject:@{@"kind":@"audio", @"session":@(generation), @"text":hypothesis ?: @"",
                                @"rms":@(maximum), @"duration":@(duration)}];
        });
    }];
    tapped = YES;
    task = [recognizer recognitionTaskWithRequest:request resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != epoch) return;
            if (result) {
                hypothesis = result.bestTranscription.formattedString;
                if (hypothesis.length) draft.stringValue = [prefix stringByAppendingString:hypothesis];
                if (measure && generation != commandSession) {
                    lastDraft = hypothesis.length ? draft.stringValue : nil;
                    lastSession = generation;
                }
            }
            if (error || result.final) {
                if (error) lastDraft = nil;
                if (commandSession == generation && !error) commandResult = [hypothesis copy];
                TDStopSpeech();
                button.title = @"Dictate";
                status.stringValue = error ? @"Recognition stopped. Check the draft." : @"Review your draft before submitting.";
            }
        });
    }];
    if (!task || ![engine startAndReturnError:nil]) {
        TDStopSpeech();
        status.stringValue = @"Could not start on-device recognition.";
        return;
    }
    active = YES;
    button.title = @"End mic";
    status.stringValue = @"Listening on device…";
}

// Command sessions have a private draft and never update the request editor.
// Only a final, successful recognition can produce an executable phrase.
uint8_t tandem_listen(void) {
    @autoreleasepool {
        if (active || TDStopped() ||
            [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized ||
            SFSpeechRecognizer.authorizationStatus != SFSpeechRecognizerAuthorizationStatusAuthorized) return 0;
        commandResult = nil;
        TDDictate([NSTextField textFieldWithString:@""], [NSTextField labelWithString:@""], [NSButton new], YES);
        commandSession = epoch;
        return active;
    }
}
uint64_t tandem_speech_packet(void) {
    @autoreleasepool {
        TDPump(.015);
        if (active && epoch == commandSession) return TDAudioPacket();
        return TDReply(@{@"kind":@"final", @"text":commandResult ?: @""});
    }
}
void tandem_silence(void) {
    TDStopSpeech();
    commandResult = nil;
    commandSession = 0;
}

// Query the local word list only. No spell-check service or learned words.
uint64_t tandem_ordinary(const uint8_t *bytes, size_t n) {
    @autoreleasepool {
        static NSSet *dictionary;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSString *list = [NSString stringWithContentsOfFile:@"/usr/share/dict/words" encoding:NSUTF8StringEncoding error:nil];
            if (list) dictionary = [NSSet setWithArray:[list componentsSeparatedByString:@"\n"]];
        });
        NSMutableString *ordinary = [NSMutableString stringWithString:@" "];
        NSString *text = TDString(bytes,n).lowercaseString;
        for (NSString *word in [text componentsSeparatedByCharactersInSet:NSCharacterSet.letterCharacterSet.invertedSet]) {
            if (word.length < 4) continue;
            BOOL protect = !dictionary || [dictionary containsObject:word];
            for (NSString *suffix in @[@"s",@"es",@"ed",@"ing",@"ly",@"ies",@"ied"]) {
                if (![word hasSuffix:suffix]) continue;
                NSString *stem = [word substringToIndex:word.length-suffix.length];
                if ([suffix hasPrefix:@"i"] && ![suffix isEqual:@"ing"]) stem = [stem stringByAppendingString:@"y"];
                if ([dictionary containsObject:stem] || [dictionary containsObject:[stem stringByAppendingString:@"e"]]) protect = YES;
            }
            if (protect) [ordinary appendFormat:@"%@ ",word];
        }
        return TDReply(ordinary);
    }
}
