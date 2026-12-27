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

void TDQuiet(void) { [voice stopSpeakingAtBoundary:AVSpeechBoundaryImmediate]; }
void TDStopSpeech(void) {
    ++epoch;
    active = NO;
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
void TDDictate(NSTextField *draft, NSTextField *status, NSButton *button) {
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
    NSUInteger generation = ++epoch;
    NSString *prefix = draft.stringValue.length ? [draft.stringValue stringByAppendingString:@" "] : @"";
    SFSpeechAudioBufferRecognitionRequest *sink = request;
    [mic installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buf, AVAudioTime *when) {
        [sink appendAudioPCMBuffer:buf];
    }];
    tapped = YES;
    task = [recognizer recognitionTaskWithRequest:request resultHandler:^(SFSpeechRecognitionResult *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != epoch) return;
            if (result.bestTranscription.formattedString.length)
                draft.stringValue = [prefix stringByAppendingString:result.bestTranscription.formattedString];
            if (error || result.final) {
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
