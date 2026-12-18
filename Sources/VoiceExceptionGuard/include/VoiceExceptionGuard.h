#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 安全安装音频输入 tap：AVAudioEngine 在格式/设备异常时会抛 Objective-C NSException（Swift 无法直接捕获）。
/// 成功返回 nil；失败返回异常名称与原因，不崩溃。
NSString * _Nullable SPInstallAudioTapSafely(AVAudioNode *node, AVAudioFormat * _Nullable format, AVAudioNodeTapBlock block);

/// 安全移除输入 tap（无 tap 或节点异常时不抛异常）。
void SPRemoveAudioTapSafely(AVAudioNode *node);

NS_ASSUME_NONNULL_END
