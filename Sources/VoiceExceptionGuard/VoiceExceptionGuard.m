#import "VoiceExceptionGuard.h"

NSString * _Nullable SPInstallAudioTapSafely(AVAudioNode *node, AVAudioFormat * _Nullable format, AVAudioNodeTapBlock block) {
    @try {
        [node installTapOnBus:0 bufferSize:1024 format:format block:block];
        return nil;
    } @catch (NSException *exception) {
        NSString *name = exception.name ?: @"NSException";
        NSString *reason = exception.reason ?: @"未知音频异常";
        return [NSString stringWithFormat:@"%@: %@", name, reason];
    }
}

void SPRemoveAudioTapSafely(AVAudioNode *node) {
    @try {
        [node removeTapOnBus:0];
    } @catch (NSException *exception) {
        // ignore: 移除失败不能影响降级/重启链路
    }
}
