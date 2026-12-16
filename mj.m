// 发送 "MJ" 后，随机播放一段蜘蛛侠视频（左半遮罩 + 右半彩色 的并排 mp4）
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include "videos.h"   // 内嵌的两个视频（kVideo0 / kVideo1）

// 第一次用到时把内嵌视频写到缓存目录，之后直接读文件
static NSURL *videoURL(int i) {
  NSString *d = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
  NSString *name = [NSString stringWithFormat:@"mj_video_v1_%d.mp4", i];
  NSURL *u = [NSURL fileURLWithPath:[d stringByAppendingPathComponent:name]];
  if (![NSFileManager.defaultManager fileExistsAtPath:u.path]) {
    NSString *b64 = [NSString stringWithUTF8String:(i == 0 ? kVideo0 : kVideo1)];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:b64
                       options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!data || ![data writeToURL:u atomically:YES]) return nil;
  }
  return u;
}

static UIWindow *keyWin(void) {
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if (![s isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) return w;
  }
  return nil;
}

@interface MJOverlay : NSObject
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItemVideoOutput *output;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) CIContext *ctx;
@property (nonatomic, strong) UIView *view;
@end

static MJOverlay *gCurrent;

@implementation MJOverlay

- (void)startWithURL:(NSURL *)url {
  UIWindow *win = keyWin();
  if (!win) { gCurrent = nil; return; }

  // 带声音播放，并且不打断抖音自己的声音
  AVAudioSession *as = [AVAudioSession sharedInstance];
  [as setCategory:AVAudioSessionCategoryPlayback
      withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
  [as setActive:YES error:nil];

  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
  self.output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:
                 @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)}];
  [item addOutput:self.output];
  self.player = [AVPlayer playerWithPlayerItem:item];

  self.view = [[UIView alloc] initWithFrame:win.bounds];
  self.view.userInteractionEnabled = NO;
  self.view.backgroundColor = UIColor.clearColor;
  self.view.clipsToBounds = YES;
  self.view.layer.contentsGravity = kCAGravityResizeAspectFill;
  [win addSubview:self.view];

  // 关闭色彩管理，让遮罩的灰度值原样当作透明度，边缘更准
  self.ctx = [CIContext contextWithOptions:@{kCIContextWorkingColorSpace: [NSNull null]}];
  self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
  [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];

  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(finish)
      name:AVPlayerItemDidPlayToEndTimeNotification object:item];
  // 保险：最多 8 秒后一定收尾
  __weak MJOverlay *wself = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [wself finish];
  });
  [self.player play];
}

- (void)tick:(CADisplayLink *)l {
  CMTime t = [self.output itemTimeForHostTime:CACurrentMediaTime()];
  if (![self.output hasNewPixelBufferForItemTime:t]) return;
  CVPixelBufferRef pb = [self.output copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
  if (!pb) return;

  CGFloat hw = CVPixelBufferGetWidth(pb) / 2.0;
  CGFloat h = CVPixelBufferGetHeight(pb);
  CIImage *src = [CIImage imageWithCVPixelBuffer:pb];

  // 左半 = 遮罩（白色处显示），右半 = 彩色画面
  CIImage *maskRGB = [src imageByCroppingToRect:CGRectMake(0, 0, hw, h)];
  CIImage *color = [[src imageByCroppingToRect:CGRectMake(hw, 0, hw, h)]
                    imageByApplyingTransform:CGAffineTransformMakeTranslation(-hw, 0)];

  // 把遮罩的亮度转成透明度
  CIFilter *cm = [CIFilter filterWithName:@"CIColorMatrix"];
  [cm setValue:maskRGB forKey:kCIInputImageKey];
  [cm setValue:[CIVector vectorWithX:0 Y:0 Z:0 W:0] forKey:@"inputRVector"];
  [cm setValue:[CIVector vectorWithX:0 Y:0 Z:0 W:0] forKey:@"inputGVector"];
  [cm setValue:[CIVector vectorWithX:0 Y:0 Z:0 W:0] forKey:@"inputBVector"];
  [cm setValue:[CIVector vectorWithX:1 Y:0 Z:0 W:0] forKey:@"inputAVector"];
  [cm setValue:[CIVector vectorWithX:0 Y:0 Z:0 W:0] forKey:@"inputBiasVector"];
  CIImage *alphaMask = cm.outputImage;

  CGRect r = CGRectMake(0, 0, hw, h);
  CIImage *clear = [[CIImage imageWithColor:[CIColor clearColor]] imageByCroppingToRect:r];
  CIFilter *bl = [CIFilter filterWithName:@"CIBlendWithAlphaMask"];
  [bl setValue:color forKey:kCIInputImageKey];
  [bl setValue:clear forKey:kCIInputBackgroundImageKey];
  [bl setValue:alphaMask forKey:kCIInputMaskImageKey];
  CIImage *out = bl.outputImage;

  CGFloat s = MIN(1.0, 720.0 / hw);   // 缩到 720 宽，播放更流畅
  out = [out imageByApplyingTransform:CGAffineTransformMakeScale(s, s)];
  CGImageRef cg = [self.ctx createCGImage:out fromRect:CGRectMake(0, 0, hw * s, h * s)];
  CVPixelBufferRelease(pb);
  if (cg) {
    self.view.layer.contents = (__bridge id)cg;
    CGImageRelease(cg);
  }
}

- (void)finish {
  if (gCurrent != self) return;
  [self.link invalidate];
  self.link = nil;
  [self.player pause];
  [self.view removeFromSuperview];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  gCurrent = nil;
}
@end

static void playRandom(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (gCurrent) return;   // 正在播放就不重复触发
    NSURL *u = videoURL((int)arc4random_uniform(2));
    if (!u) return;
    MJOverlay *o = [MJOverlay new];
    gCurrent = o;
    [o startWithURL:u];
  });
}

// 监听输入框：文字从 "MJ" 变成空（= 发送后被清空）时触发
static void hookSetter(Class c, SEL sel, BOOL attr) {
  Method m = class_getInstanceMethod(c, sel);
  if (!m) return;
  IMP orig = method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^(id self_, id val) {
    NSString *old = [self_ text];
    ((void (*)(id, SEL, id))orig)(self_, sel, val);
    NSString *now = attr ? [(NSAttributedString *)val string] : val;
    NSString *t = [old stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (now.length == 0 && [t caseInsensitiveCompare:@"MJ"] == NSOrderedSame) playRandom();
  }));
}

__attribute__((constructor))
static void mj_init(void) {
  hookSetter(UITextView.class,  @selector(setText:), NO);
  hookSetter(UITextView.class,  @selector(setAttributedText:), YES);
  hookSetter(UITextField.class, @selector(setText:), NO);
  hookSetter(UITextField.class, @selector(setAttributedText:), YES);
}
