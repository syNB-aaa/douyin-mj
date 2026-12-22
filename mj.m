// MJ 特效插件
// 1) 私信里发送 "MJ" → 在聊天页上随机播放一段蜘蛛侠视频（左滑返回会跟着页面滑走）
// 2) 私信打字时出现一只会跟着敲键盘的小黑猫桌宠（可拖动）
// 3) 好友来消息时蜘蛛侠出场，头上跟着一个"XXX给你发了一条信息"的漫画气泡
// 4) 设置页里的 MJ 入口：开关、概率滑块、预览、诊断记录
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#include "videos.h"   // 内嵌的两个视频（kVideo0 = 荡过去发爱心, kVideo1 = 倒挂说 Hi）
#include "tracks.h"   // 蜘蛛侠头部位置（气泡跟随用）

static NSString *const kMJEnabledKey = @"mj_effect_enabled";
static NSString *const kMJProbSwingKey = @"mj_prob_swing";
static NSString *const kMJPetKey = @"mj_pet_enabled";
static NSString *const kMJPetPosKey = @"mj_pet_pos";
static NSString *const kMJMsgKey = @"mj_msg_enabled";
static NSString *const kMJMsgProbKey = @"mj_msg_prob_swing";
static NSString *const kMJDiagKey = @"mj_diag_enabled";
static NSString *const kMJLogKey = @"mj_diag_log";
static NSString *const kAuthorID = @"syNB666chi78";
static NSString *const kMJSettingsDisabledKey = @"mj_settings_disabled";
static char kLastTextAssoc;   // 桌宠记住输入框上一次的文字

static BOOL boolPref(NSString *k, BOOL d) {
  id v = [NSUserDefaults.standardUserDefaults objectForKey:k];
  return v ? [v boolValue] : d;
}
static NSInteger probPref(NSString *k) {   // 「荡过去发爱心」的概率 0~100，默认 50
  id v = [NSUserDefaults.standardUserDefaults objectForKey:k];
  NSInteger p = v ? [v integerValue] : 50;
  return MAX(0, MIN(100, p));
}

#pragma mark - 诊断记录（用来摸清抖音收到私信时的内部动静）

static BOOL gDiagOn = NO;
static void mjInstallDiagHooks(void);
static NSMutableArray<NSString *> *gLog;
static NSObject *gLogLock;

static NSString *clip(NSString *s, NSUInteger n) {
  if (![s isKindOfClass:NSString.class]) return @"";
  return s.length > n ? [[s substringToIndex:n] stringByAppendingString:@"…"] : s;
}

static void diagLoad(void) {
  gLogLock = [NSObject new];
  NSArray *a = [NSUserDefaults.standardUserDefaults arrayForKey:kMJLogKey];
  gLog = a ? [a mutableCopy] : [NSMutableArray array];
  gDiagOn = boolPref(kMJDiagKey, NO);
}
static void diagSave(void) {
  NSArray *copy;
  @synchronized (gLogLock) { copy = [gLog copy]; }
  [NSUserDefaults.standardUserDefaults setObject:copy forKey:kMJLogKey];
}
static void diagLog(NSString *fmt, ...) {
  if (!gDiagOn) return;
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  NSString *tm = [NSDateFormatter localizedStringFromDate:[NSDate date]
                    dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle];
  @synchronized (gLogLock) {
    [gLog addObject:[NSString stringWithFormat:@"%@ %@", tm, s]];
    while (gLog.count > 300) [gLog removeObjectAtIndex:0];
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    static BOOL pending = NO;
    if (pending) return;
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      pending = NO;
      diagSave();
    });
  });
}
static NSString *diagText(void) {
  @synchronized (gLogLock) { return [gLog componentsJoinedByString:@"\n"]; }
}
static void diagClear(void) {
  @synchronized (gLogLock) { [gLog removeAllObjects]; }
  diagSave();
}
static NSString *diagKeys(NSDictionary *d) {
  if (![d isKindOfClass:NSDictionary.class]) return @"";
  NSMutableArray *parts = [NSMutableArray array];
  for (id k in d) {
    if (parts.count >= 12) break;
    id v = d[k];
    NSString *vs = [v isKindOfClass:NSString.class] ? clip(v, 14) : NSStringFromClass([v class]);
    [parts addObject:[NSString stringWithFormat:@"%@=%@", clip([k description], 24), vs]];
  }
  return [parts componentsJoinedByString:@", "];
}

#pragma mark - 通用小工具

static UIColor *dynColor(CGFloat lr, CGFloat lg, CGFloat lb, CGFloat dr, CGFloat dg, CGFloat db) {
  return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
    if (tc.userInterfaceStyle == UIUserInterfaceStyleDark)
      return [UIColor colorWithRed:dr green:dg blue:db alpha:1];
    return [UIColor colorWithRed:lr green:lg blue:lb alpha:1];
  }];
}
static UIColor *pageBG(void) { return dynColor(0.937, 0.937, 0.941, 0.04, 0.04, 0.05); }
static UIColor *cardBG(void) { return dynColor(1, 1, 1, 0.11, 0.11, 0.12); }

static UIWindow *keyWin(void) {
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if (![s isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) return w;
  }
  return nil;
}

static void showToast(NSString *text, NSTimeInterval dur) {
  dispatch_async(dispatch_get_main_queue(), ^{
    UIWindow *w = keyWin();
    if (!w) return;
    UILabel *l = [UILabel new];
    l.text = text;
    l.numberOfLines = 0;
    l.font = [UIFont systemFontOfSize:13];
    l.textColor = UIColor.whiteColor;
    l.textAlignment = NSTextAlignmentCenter;
    l.backgroundColor = [UIColor colorWithWhite:0 alpha:0.78];
    l.layer.cornerRadius = 10;
    l.layer.masksToBounds = YES;
    CGSize s = [l sizeThatFits:CGSizeMake(w.bounds.size.width - 80, CGFLOAT_MAX)];
    CGFloat bw = MIN(s.width + 28, w.bounds.size.width - 40), bh = s.height + 18;
    l.frame = CGRectMake((w.bounds.size.width - bw) / 2, w.bounds.size.height * 0.80, bw, bh);
    [w addSubview:l];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dur * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [l removeFromSuperview]; });
  });
}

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

// 找到输入框所在的"页面"（页面栈里直接那一层）
static UIViewController *pageVCForView(UIView *v) {
  UIResponder *r = v;
  UIViewController *vc = nil;
  while (r) {
    if ([r isKindOfClass:UIViewController.class]) { vc = (UIViewController *)r; break; }
    r = r.nextResponder;
  }
  while (vc.parentViewController &&
         ![vc.parentViewController isKindOfClass:UINavigationController.class] &&
         ![vc.parentViewController isKindOfClass:UITabBarController.class]) {
    vc = vc.parentViewController;
  }
  return vc;
}

#pragma mark - 漫画气泡

@interface MJBubbleView : UIView
@property (nonatomic, assign) CGFloat tailX;        // 尖角的横坐标（相对气泡）
@property (nonatomic, assign) BOOL tailBelow;       // YES：尖角在气泡下面（气泡在头上方）
- (instancetype)initWithText:(NSString *)t;
- (CGSize)preferredSizeForMaxWidth:(CGFloat)mw;
@end

static const CGFloat kTail = 14, kPadX = 14, kPadY = 10;

@implementation MJBubbleView {
  UILabel *_label;
  CAShapeLayer *_shape;
}
- (instancetype)initWithText:(NSString *)t {
  self = [super initWithFrame:CGRectZero];
  if (!self) return nil;
  _shape = [CAShapeLayer layer];
  _shape.fillColor = UIColor.whiteColor.CGColor;
  _shape.strokeColor = UIColor.blackColor.CGColor;
  _shape.lineWidth = 2.5;
  _shape.lineJoin = kCALineJoinRound;
  _shape.shadowColor = UIColor.blackColor.CGColor;
  _shape.shadowOpacity = 0.25;
  _shape.shadowRadius = 3;
  _shape.shadowOffset = CGSizeMake(0, 2);
  [self.layer addSublayer:_shape];
  _label = [UILabel new];
  _label.text = t;
  _label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightHeavy];
  _label.textColor = UIColor.blackColor;
  _label.numberOfLines = 0;
  _label.textAlignment = NSTextAlignmentCenter;
  [self addSubview:_label];
  return self;
}
- (CGSize)preferredSizeForMaxWidth:(CGFloat)mw {
  CGSize ts = [_label sizeThatFits:CGSizeMake(mw - 2 * kPadX, CGFLOAT_MAX)];
  return CGSizeMake(ceil(ts.width) + 2 * kPadX, ceil(ts.height) + 2 * kPadY + kTail);
}
- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
  CGFloat lw = 1.5, r = 16, half = 9;
  CGFloat x0 = lw, x1 = W - lw;
  CGFloat y0 = self.tailBelow ? lw : kTail + lw;
  CGFloat y1 = self.tailBelow ? H - kTail - lw : H - lw;
  CGFloat tx = MAX(x0 + r + half, MIN(x1 - r - half, self.tailX));
  // 气泡和尖角是同一条轮廓线，接口处天然没有横线
  UIBezierPath *p = [UIBezierPath bezierPath];
  [p moveToPoint:CGPointMake(x0 + r, y0)];
  if (!self.tailBelow) {
    [p addLineToPoint:CGPointMake(tx - half, y0)];
    [p addLineToPoint:CGPointMake(tx, lw)];
    [p addLineToPoint:CGPointMake(tx + half, y0)];
  }
  [p addLineToPoint:CGPointMake(x1 - r, y0)];
  [p addArcWithCenter:CGPointMake(x1 - r, y0 + r) radius:r startAngle:-M_PI_2 endAngle:0 clockwise:YES];
  [p addLineToPoint:CGPointMake(x1, y1 - r)];
  [p addArcWithCenter:CGPointMake(x1 - r, y1 - r) radius:r startAngle:0 endAngle:M_PI_2 clockwise:YES];
  if (self.tailBelow) {
    [p addLineToPoint:CGPointMake(tx + half, y1)];
    [p addLineToPoint:CGPointMake(tx, H - lw)];
    [p addLineToPoint:CGPointMake(tx - half, y1)];
  }
  [p addLineToPoint:CGPointMake(x0 + r, y1)];
  [p addArcWithCenter:CGPointMake(x0 + r, y1 - r) radius:r startAngle:M_PI_2 endAngle:M_PI clockwise:YES];
  [p addLineToPoint:CGPointMake(x0, y0 + r)];
  [p addArcWithCenter:CGPointMake(x0 + r, y0 + r) radius:r startAngle:M_PI endAngle:M_PI + M_PI_2 clockwise:YES];
  [p closePath];
  _shape.path = p.CGPath;
  CGFloat bodyY = self.tailBelow ? 0 : kTail;
  _label.frame = CGRectMake(kPadX, bodyY + kPadY, W - 2 * kPadX, H - kTail - 2 * kPadY);
}
@end

#pragma mark - 特效播放（左半遮罩 + 右半彩色 的并排视频）

@interface MJOverlay : NSObject
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItemVideoOutput *output;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) CIContext *ctx;
@property (nonatomic, strong) UIView *view;
@property (nonatomic, assign) float rate;
@property (nonatomic, assign) const int16_t *track;   // 头部位置轨迹（可为空）
@property (nonatomic, assign) int trackN;
@property (nonatomic, assign) BOOL bubbleAbove;       // YES：气泡在头上面
@property (nonatomic, copy) NSString *bubbleText;
@property (nonatomic, strong) MJBubbleView *bubble;
@property (nonatomic, copy) NSString *prevCategory;
@property (nonatomic, assign) NSUInteger prevOptions;
@end

static MJOverlay *gCurrent;

@implementation MJOverlay

- (void)startWithURL:(NSURL *)url host:(UIView *)host {
  UIView *parent = host;
  if (!parent) parent = keyWin();
  if (!parent) { gCurrent = nil; return; }
  if (self.rate <= 0) self.rate = 1.0;

  AVAudioSession *as = [AVAudioSession sharedInstance];
  self.prevCategory = as.category;
  self.prevOptions = as.categoryOptions;
  [as setCategory:AVAudioSessionCategoryPlayback
      withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
  [as setActive:YES error:nil];

  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
  item.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmSpectral;   // 变慢时声音不变调
  self.output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:
                 @{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)}];
  [item addOutput:self.output];
  self.player = [AVPlayer playerWithPlayerItem:item];

  self.view = [[UIView alloc] initWithFrame:parent.bounds];
  self.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
  self.view.userInteractionEnabled = NO;
  self.view.backgroundColor = UIColor.clearColor;
  self.view.clipsToBounds = YES;
  self.view.layer.contentsGravity = kCAGravityResizeAspectFill;
  [parent addSubview:self.view];

  if (self.bubbleText.length && self.track) {
    self.bubble = [[MJBubbleView alloc] initWithText:self.bubbleText];
    self.bubble.alpha = 0;
    [self.view addSubview:self.bubble];
  }

  static CIContext *sharedCtx;
  static dispatch_once_t ctxOnce;
  dispatch_once(&ctxOnce, ^{ sharedCtx = [CIContext contextWithOptions:@{kCIContextWorkingColorSpace: [NSNull null]}]; });
  self.ctx = sharedCtx;
  self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
  [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];

  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(finish)
      name:AVPlayerItemDidPlayToEndTimeNotification object:item];
  __weak MJOverlay *wself = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [wself finish];
  });
  if (self.rate != 1.0) [self.player playImmediatelyAtRate:self.rate];
  else [self.player play];
}

- (void)tick:(CADisplayLink *)l {
  // 页面已经被退出（不在屏幕上了）就收尾，声音也一起停
  if (!self.view.window) { [self finish]; return; }

  CMTime t = [self.output itemTimeForHostTime:CACurrentMediaTime()];
  if (![self.output hasNewPixelBufferForItemTime:t]) return;
  CVPixelBufferRef pb = [self.output copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
  if (!pb) return;

  CGFloat hw = CVPixelBufferGetWidth(pb) / 2.0;
  CGFloat h = CVPixelBufferGetHeight(pb);
  CIImage *src = [CIImage imageWithCVPixelBuffer:pb];

  CIImage *maskRGB = [src imageByCroppingToRect:CGRectMake(0, 0, hw, h)];
  CIImage *color = [[src imageByCroppingToRect:CGRectMake(hw, 0, hw, h)]
                    imageByApplyingTransform:CGAffineTransformMakeTranslation(-hw, 0)];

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

  CGFloat s = MIN(1.0, 720.0 / hw);
  out = [out imageByApplyingTransform:CGAffineTransformMakeScale(s, s)];
  CGImageRef cg = [self.ctx createCGImage:out fromRect:CGRectMake(0, 0, hw * s, h * s)];
  CVPixelBufferRelease(pb);
  if (cg) {
    self.view.layer.contents = (__bridge id)cg;
    CGImageRelease(cg);
  }
  if (self.bubble) [self updateBubbleAt:t videoSize:CGSizeMake(hw, h)];
}

// 让气泡一直跟着蜘蛛侠的头
- (void)updateBubbleAt:(CMTime)t videoSize:(CGSize)vs {
  double fi = MAX(0, CMTimeGetSeconds(t)) * 30.0;
  int i0 = MIN((int)floor(fi), self.trackN - 1);
  int i1 = MIN(i0 + 1, self.trackN - 1);
  double f = MIN(1.0, fi - i0);
  const int16_t *a = self.track + i0 * 3, *b = self.track + i1 * 3;
  if (!(a[2] && b[2])) {
    if (self.bubble.alpha > 0) [UIView animateWithDuration:0.15 animations:^{ self.bubble.alpha = 0; }];
    return;
  }
  double nx = (a[0] * (1 - f) + b[0] * f) / 1000.0;
  double ny = (a[1] * (1 - f) + b[1] * f) / 1000.0;
  CGSize v = self.view.bounds.size;
  CGFloat sc = MAX(v.width / vs.width, v.height / vs.height);   // 和铺满屏幕的算法一致
  CGFloat dx = (v.width - vs.width * sc) / 2, dy = (v.height - vs.height * sc) / 2;
  CGFloat px = dx + nx * vs.width * sc, py = dy + ny * vs.height * sc;

  CGSize bs = [self.bubble preferredSizeForMaxWidth:MIN(240, v.width - 24)];
  CGFloat bx = MAX(12, MIN(v.width - 12 - bs.width, px - bs.width / 2));
  CGFloat by = self.bubbleAbove ? (py - 8 - bs.height) : (py + 8);
  by = MAX(50, MIN(v.height - bs.height - 20, by));
  self.bubble.tailBelow = self.bubbleAbove;
  self.bubble.tailX = px - bx;
  self.bubble.bounds = CGRectMake(0, 0, bs.width, bs.height);
  self.bubble.center = CGPointMake(bx + bs.width / 2, by + bs.height / 2);
  [self.bubble setNeedsLayout];
  if (self.bubble.alpha < 0.01) {   // 出现时轻轻弹一下
    self.bubble.transform = CGAffineTransformMakeScale(0.6, 0.6);
    [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.65 initialSpringVelocity:0.4 options:0
                     animations:^{ self.bubble.alpha = 1; self.bubble.transform = CGAffineTransformIdentity; }
                     completion:nil];
  }
}

- (void)finish {
  if (gCurrent != self) return;
  [self.link invalidate];
  self.link = nil;
  [self.player pause];
  AVAudioSession *as = [AVAudioSession sharedInstance];
  if (self.prevCategory && [as.category isEqualToString:AVAudioSessionCategoryPlayback] &&
      as.categoryOptions == AVAudioSessionCategoryOptionMixWithOthers)
    [as setCategory:self.prevCategory withOptions:self.prevOptions error:nil];
  [self.view removeFromSuperview];
  [NSNotificationCenter.defaultCenter removeObserver:self];
  gCurrent = nil;
}
@end

#pragma mark - 触发：发送 MJ

static void playFromView(UIView *src) {
  if (!boolPref(kMJEnabledKey, YES)) return;
  __weak UIView *w = src;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (gCurrent) return;
    NSURL *u = videoURL(((NSInteger)arc4random_uniform(100) < probPref(kMJProbSwingKey)) ? 0 : 1);
    if (!u) return;
    UIView *s = w;
    UIViewController *vc = s ? pageVCForView(s) : nil;
    UIView *host = (vc && vc.isViewLoaded && vc.view.window) ? vc.view : nil;
    MJOverlay *o = [MJOverlay new];
    gCurrent = o;
    [o startWithURL:u host:host];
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
    if (objc_getAssociatedObject(self_, &kLastTextAssoc))   // 程序改了文字（比如发送后清空），同步一下
      objc_setAssociatedObject(self_, &kLastTextAssoc, now ?: @"", OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSString *t = [old stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (now.length == 0 && [t caseInsensitiveCompare:@"MJ"] == NSOrderedSame) playFromView(self_);
  }));
}

#pragma mark - 触发：好友来消息

// force = YES 用于设置页里的"预览"，不受开关限制
static void mjPlayMessageSpider(NSString *name, BOOL force) {
  dispatch_async(dispatch_get_main_queue(), ^{
    if (!force && !boolPref(kMJMsgKey, YES)) return;
    if (gCurrent) return;
    static CFTimeInterval last = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (!force && now - last < 5) return;
    last = now;
    BOOL swing = (NSInteger)arc4random_uniform(100) < probPref(kMJMsgProbKey);
    NSURL *u = videoURL(swing ? 0 : 1);
    UIWindow *w = keyWin();
    if (!u || !w) return;
    MJOverlay *o = [MJOverlay new];
    gCurrent = o;
    o.rate = 1.0;   // 正常速度
    o.track = swing ? kTrackSwing : kTrackDrop;
    o.trackN = swing ? kTrackSwingN : kTrackDropN;
    o.bubbleAbove = swing;   // 荡过去：气泡在头上方；倒挂：气泡在头下方（他倒着，也就是他的"头顶"）
    o.bubbleText = [NSString stringWithFormat:@"%@给你发了一条信息", name.length ? name : @"好友"];
    [o startWithURL:u host:w];
  });
}

static void mjHandleForegroundNotification(UNNotification *n) {
  UNNotificationContent *c = n.request.content;
  NSString *title = c.title ?: @"", *body = c.body ?: @"";
  diagLog(@"[推送] title=%@ body=%@ info={%@}", clip(title, 12), clip(body, 12), diagKeys(c.userInfo));
  if (!title.length || !body.length) return;
  for (NSString *bad in @[@"赞", @"评论", @"关注", @"粉丝", @"直播", @"@", @"收藏", @"推荐", @"红包", @"活动"]) {
    if ([title containsString:bad] || [body containsString:bad]) return;
  }
  NSString *name = title;
  if ([title isEqualToString:@"抖音"]) {
    NSRange r = [body rangeOfString:@"："];
    if (r.location == NSNotFound) r = [body rangeOfString:@":"];
    if (r.location == NSNotFound || r.location == 0 || r.location > 20) return;
    name = [body substringToIndex:r.location];
  }
  mjPlayMessageSpider(name, NO);
}

#pragma mark - 点击抖音号：跳转搜索

static void jumpToAuthor(void) {
  UIPasteboard.generalPasteboard.string = kAuthorID;   // 保底：复制抖音号
  NSString *enc = [kAuthorID stringByAddingPercentEncodingWithAllowedCharacters:
                   NSCharacterSet.URLQueryAllowedCharacterSet];
  NSArray<NSString *> *cands = @[
    [@"snssdk1128://search/tabs?keyword=" stringByAppendingString:enc],
    [@"snssdk1128://search?keyword=" stringByAppendingString:enc],
  ];
  showToast(@"已复制抖音号，如未自动搜索请到搜索框粘贴", 2.2);
  __block void (^tryNext)(NSUInteger) = nil;
  tryNext = ^(NSUInteger i) {
    if (i >= cands.count) { tryNext = nil; return; }
    NSURL *u = [NSURL URLWithString:cands[i]];
    [UIApplication.sharedApplication openURL:u options:@{} completionHandler:^(BOOL ok) {
      if (!ok) tryNext(i + 1); else tryNext = nil;
    }];
  };
  tryNext(0);
}

#pragma mark - 设置页用到的小组件

@interface MJRow : UIView
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) UIView *accessory;
@property (nonatomic, copy) void (^onTap)(void);
- (instancetype)initWithTitle:(NSString *)title accessory:(UIView *)acc tap:(void (^)(void))tap;
@end

@implementation MJRow
- (instancetype)initWithTitle:(NSString *)title accessory:(UIView *)acc tap:(void (^)(void))tap {
  self = [super initWithFrame:CGRectMake(0, 0, 100, 53)];
  if (!self) return nil;
  _label = [UILabel new];
  _label.text = title;
  _label.font = [UIFont systemFontOfSize:15];
  _label.textColor = UIColor.labelColor;
  [self addSubview:_label];
  _accessory = acc;
  if (acc) [self addSubview:acc];
  _onTap = tap;
  if (tap) [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
  return self;
}
- (void)tapped { if (self.onTap) self.onTap(); }
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
  if (self.onTap) self.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.14];
  [super touchesBegan:t withEvent:e];
}
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
  [UIView animateWithDuration:0.25 animations:^{ self.backgroundColor = UIColor.clearColor; }];
  [super touchesEnded:t withEvent:e];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e {
  [UIView animateWithDuration:0.25 animations:^{ self.backgroundColor = UIColor.clearColor; }];
  [super touchesCancelled:t withEvent:e];
}
- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat W = self.bounds.size.width, H = self.bounds.size.height, aw = 0;
  if (_accessory) {
    CGSize s = _accessory.bounds.size;
    aw = s.width;
    _accessory.center = CGPointMake(W - 16 - s.width / 2, H / 2);
  }
  _label.frame = CGRectMake(17, 0, W - 17 - (aw ? aw + 24 : 17), H);
}
@end

// 概率滑块：拖一下，左右两边自动凑成 100%
@interface MJSliderRow : UIView
- (instancetype)initWithLeft:(NSString *)l right:(NSString *)r key:(NSString *)key;
@end

@implementation MJSliderRow {
  UILabel *_lL, *_rL;
  UISlider *_slider;
  NSString *_lt, *_rt, *_key;
}
- (instancetype)initWithLeft:(NSString *)l right:(NSString *)r key:(NSString *)key {
  self = [super initWithFrame:CGRectMake(0, 0, 100, 78)];
  if (!self) return nil;
  _lt = l; _rt = r; _key = key;
  _lL = [UILabel new];
  _rL = [UILabel new];
  for (UILabel *x in @[_lL, _rL]) {
    x.font = [UIFont systemFontOfSize:13];
    x.textColor = UIColor.labelColor;
    [self addSubview:x];
  }
  _rL.textAlignment = NSTextAlignmentRight;
  _lL.userInteractionEnabled = YES;   // 点数字可以弹出键盘直接输入
  _rL.userInteractionEnabled = YES;
  [_lL addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapLeft)]];
  [_rL addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapRight)]];
  _slider = [UISlider new];
  _slider.minimumValue = 0;
  _slider.maximumValue = 100;
  _slider.value = probPref(key);
  [_slider addTarget:self action:@selector(changed) forControlEvents:UIControlEventValueChanged];
  [self addSubview:_slider];
  [self refresh];
  return self;
}
- (void)changed {
  NSInteger v = lround(_slider.value);
  _slider.value = v;
  [NSUserDefaults.standardUserDefaults setInteger:v forKey:_key];
  [self refresh];
}
- (NSAttributedString *)styled:(NSString *)name value:(NSInteger)v {
  NSMutableAttributedString *a = [[NSMutableAttributedString alloc]
      initWithString:[NSString stringWithFormat:@"%@ ", name]
      attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:13],
                   NSForegroundColorAttributeName: UIColor.labelColor}];
  [a appendAttributedString:[[NSAttributedString alloc]
      initWithString:[NSString stringWithFormat:@"%ld%%", (long)v]
      attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold],
                   NSForegroundColorAttributeName: UIColor.systemBlueColor,
                   NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle)}]];
  return a;
}
- (void)refresh {
  NSInteger v = lround(_slider.value);
  _lL.attributedText = [self styled:_lt value:v];
  _rL.attributedText = [self styled:_rt value:100 - v];
}
- (void)tapLeft { [self promptForSide:YES]; }
- (void)tapRight { [self promptForSide:NO]; }

// 弹出键盘，输入其中一边的百分比，另一边自动变成 100 减去它
- (void)promptForSide:(BOOL)left {
  UIResponder *r = self;
  while (r && ![r isKindOfClass:UIViewController.class]) r = r.nextResponder;
  UIViewController *vc = (UIViewController *)r;
  if (!vc) return;
  NSInteger cur = lround(_slider.value);
  UIAlertController *a = [UIAlertController
      alertControllerWithTitle:[NSString stringWithFormat:@"「%@」的概率", left ? _lt : _rt]
      message:@"输入 0~100，另一边会自动变成 100 减去它"
      preferredStyle:UIAlertControllerStyleAlert];
  [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
    tf.keyboardType = UIKeyboardTypeNumberPad;
    tf.text = @(left ? cur : 100 - cur).stringValue;
    tf.clearsOnBeginEditing = YES;
  }];
  __weak MJSliderRow *ws = self;
  __weak UIAlertController *wa = a;
  [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
  [a addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *act) {
    MJSliderRow *me = ws;
    NSString *t = wa.textFields.firstObject.text;
    if (!me || t.length == 0) return;
    NSInteger v = MAX(0, MIN(100, t.integerValue));
    me->_slider.value = left ? v : 100 - v;
    [me changed];
  }]];
  [vc presentViewController:a animated:YES completion:nil];
}
- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat W = self.bounds.size.width;
  _lL.frame = CGRectMake(17, 4, W / 2 - 17, 34);
  _rL.frame = CGRectMake(W / 2, 4, W / 2 - 16, 34);
  _slider.frame = CGRectMake(17, 40, W - 33, 28);
}
@end

@interface MJCardView : UIView
@property (nonatomic, copy) NSArray<UIView *> *rows;
+ (instancetype)cardWithRows:(NSArray<UIView *> *)rows;
- (CGFloat)contentHeight;
@end

@implementation MJCardView {
  NSMutableArray<CALayer *> *_seps;
}
+ (instancetype)cardWithRows:(NSArray<UIView *> *)rows {
  MJCardView *c = [MJCardView new];
  c.backgroundColor = cardBG();
  c.layer.cornerRadius = 12;
  c.layer.masksToBounds = YES;
  c.rows = rows;
  c->_seps = [NSMutableArray array];
  for (UIView *r in rows) [c addSubview:r];
  for (NSUInteger i = 1; i < rows.count; i++) {
    CALayer *s = [CALayer layer];
    s.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.25].CGColor;
    [c.layer addSublayer:s];
    [c->_seps addObject:s];
  }
  return c;
}
- (CGFloat)contentHeight {
  CGFloat h = 0;
  for (UIView *r in self.rows) h += r.frame.size.height;
  return h;
}
- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat y = 0, W = self.bounds.size.width;
  NSUInteger i = 0;
  for (UIView *r in self.rows) {
    CGFloat h = r.frame.size.height;
    r.frame = CGRectMake(0, y, W, h);
    if (i > 0) _seps[i - 1].frame = CGRectMake(17, y - 0.25, W - 17, 0.5);
    y += h;
    i++;
  }
}
@end

#pragma mark - 页面基类（返回键 + 标题）

@interface MJBaseVC : UIViewController
@property (nonatomic, copy) NSString *pageTitle;
@property (nonatomic, readonly) CGRect contentRect;
- (void)layoutContent;
@end

@implementation MJBaseVC {
  UIButton *_back;
  UILabel *_title;
  BOOL _prevHidden;
}
- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = pageBG();
  _back = [UIButton buttonWithType:UIButtonTypeSystem];
  UIImageSymbolConfiguration *cfg =
      [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
  [_back setImage:[UIImage systemImageNamed:@"chevron.left" withConfiguration:cfg] forState:UIControlStateNormal];
  _back.tintColor = UIColor.labelColor;
  [_back addTarget:self action:@selector(goBack) forControlEvents:UIControlEventTouchUpInside];
  [self.view addSubview:_back];
  _title = [UILabel new];
  _title.text = self.pageTitle;
  _title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
  _title.textColor = UIColor.labelColor;
  _title.textAlignment = NSTextAlignmentCenter;
  [self.view addSubview:_title];
}
- (void)viewWillAppear:(BOOL)animated {
  [super viewWillAppear:animated];
  if (self.navigationController) {
    _prevHidden = self.navigationController.navigationBarHidden;
    [self.navigationController setNavigationBarHidden:YES animated:animated];
  }
}
- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  if (self.navigationController && !_prevHidden)
    [self.navigationController setNavigationBarHidden:NO animated:animated];
}
- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  CGFloat W = self.view.bounds.size.width, H = self.view.bounds.size.height;
  CGFloat top = self.view.safeAreaInsets.top;
  _back.frame = CGRectMake(8, top, 44, 44);
  _title.frame = CGRectMake(60, top, W - 120, 44);
  _contentRect = CGRectMake(0, top + 44, W, H - top - 44);
  [self layoutContent];
}
- (void)layoutContent {}
- (void)goBack {
  if (self.navigationController && self.navigationController.viewControllers.count > 1)
    [self.navigationController popViewControllerAnimated:YES];
  else
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

#pragma mark - 诊断记录页

@interface MJLogVC : MJBaseVC
@end

@implementation MJLogVC {
  UITextView *_tv;
  UIButton *_copy, *_clear;
  NSTimer *_timer;
  NSString *_lastText;
}
- (void)viewDidLoad {
  self.pageTitle = @"诊断记录";
  [super viewDidLoad];
  _copy = [UIButton buttonWithType:UIButtonTypeSystem];
  [_copy setTitle:@"复制全部" forState:UIControlStateNormal];
  [_copy addTarget:self action:@selector(doCopy) forControlEvents:UIControlEventTouchUpInside];
  _clear = [UIButton buttonWithType:UIButtonTypeSystem];
  [_clear setTitle:@"清空" forState:UIControlStateNormal];
  [_clear addTarget:self action:@selector(doClear) forControlEvents:UIControlEventTouchUpInside];
  _tv = [UITextView new];
  _tv.editable = NO;
  _tv.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
  _tv.textColor = UIColor.labelColor;
  _tv.backgroundColor = cardBG();
  _tv.layer.cornerRadius = 12;
  _tv.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 8);
  [self.view addSubview:_copy];
  [self.view addSubview:_clear];
  [self.view addSubview:_tv];
  [self reload];
}
- (void)reload {
  NSString *t = diagText();
  _lastText = t;
  _tv.text = t.length ? t : @"（还没有记录）\n\n打开「收集诊断记录」开关，这里会马上出现一行「开始记录」。之后你在抖音里切换页面、收到通知或弹出提示，都会一条条出现在这里（每秒自动刷新）。";
  if (t.length) [_tv scrollRangeToVisible:NSMakeRange(_tv.text.length, 0)];
}
- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  __weak MJLogVC *w = self;
  _timer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
    MJLogVC *me = w;
    if (me && ![diagText() isEqualToString:me->_lastText]) [me reload];
  }];
}
- (void)viewWillDisappear:(BOOL)animated {
  [super viewWillDisappear:animated];
  [_timer invalidate];
  _timer = nil;
}
- (void)layoutContent {
  CGRect c = self.contentRect;
  CGFloat W = c.size.width;
  _copy.frame = CGRectMake(16, c.origin.y + 4, 100, 36);
  _clear.frame = CGRectMake(W - 116, c.origin.y + 4, 100, 36);
  _tv.frame = CGRectMake(16, c.origin.y + 44, W - 32, c.size.height - 44 - self.view.safeAreaInsets.bottom - 8);
}
- (void)doCopy {
  UIPasteboard.generalPasteboard.string = diagText();
  showToast(@"已复制", 1.5);
}
- (void)doClear {
  diagClear();
  [self reload];
}
@end

#pragma mark - MJ 设置页

static char kSwitchKeyAssoc;

@interface MJPageVC : MJBaseVC
@end

@implementation MJPageVC {
  UIScrollView *_scroll;
  NSArray<MJCardView *> *_cards;
}

- (MJRow *)switchRow:(NSString *)title key:(NSString *)key def:(BOOL)d {
  UISwitch *sw = [UISwitch new];
  sw.onTintColor = [UIColor colorWithRed:0.42 green:0.87 blue:0.55 alpha:1];
  sw.on = boolPref(key, d);
  objc_setAssociatedObject(sw, &kSwitchKeyAssoc, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
  [sw addTarget:self action:@selector(prefSwitched:) forControlEvents:UIControlEventValueChanged];
  return [[MJRow alloc] initWithTitle:title accessory:sw tap:nil];
}

- (MJRow *)chevRow:(NSString *)title tap:(void (^)(void))tap {
  UIImageView *chev = [[UIImageView alloc] initWithImage:
      [UIImage systemImageNamed:@"chevron.right" withConfiguration:
       [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
  chev.tintColor = [UIColor colorWithWhite:0.55 alpha:1];
  chev.contentMode = UIViewContentModeScaleAspectFit;
  chev.bounds = CGRectMake(0, 0, 8, 14);
  return [[MJRow alloc] initWithTitle:title accessory:chev tap:tap];
}

- (void)prefSwitched:(UISwitch *)s {
  NSString *k = objc_getAssociatedObject(s, &kSwitchKeyAssoc);
  if (!k) return;
  [NSUserDefaults.standardUserDefaults setBool:s.isOn forKey:k];
  if ([k isEqualToString:kMJDiagKey]) {
    gDiagOn = s.isOn;
    if (gDiagOn) { mjInstallDiagHooks(); diagLog(@"[开始记录] 诊断已开启"); }
  }
}

- (void)viewDidLoad {
  self.pageTitle = @"MJ特效";
  [super viewDidLoad];
  _scroll = [UIScrollView new];
  _scroll.alwaysBounceVertical = YES;
  [self.view addSubview:_scroll];

  __weak MJPageVC *ws = self;
  MJCardView *a = [MJCardView cardWithRows:@[
    [self switchRow:@"MJ特效" key:kMJEnabledKey def:YES],
    [[MJSliderRow alloc] initWithLeft:@"荡过去发爱心" right:@"倒挂说 Hi" key:kMJProbSwingKey],
  ]];
  MJCardView *b = [MJCardView cardWithRows:@[
    [self switchRow:@"桌宠小黑猫（私信打字时出现）" key:kMJPetKey def:YES],
  ]];
  MJCardView *c = [MJCardView cardWithRows:@[
    [self switchRow:@"好友来消息时蜘蛛侠出场" key:kMJMsgKey def:YES],
    [[MJSliderRow alloc] initWithLeft:@"荡过去" right:@"倒挂说 Hi" key:kMJMsgProbKey],
    [self chevRow:@"预览效果" tap:^{ mjPlayMessageSpider(@"小明", YES); }],
    [self switchRow:@"收集诊断记录" key:kMJDiagKey def:NO],
    [self chevRow:@"查看诊断记录" tap:^{
      MJLogVC *v = [MJLogVC new];
      v.overrideUserInterfaceStyle = ws.traitCollection.userInterfaceStyle;
      [ws.navigationController pushViewController:v animated:YES];
    }],
  ]];
  NSMutableArray *drows = [NSMutableArray array];
  if ([NSUserDefaults.standardUserDefaults boolForKey:kMJSettingsDisabledKey]) {
    [drows addObject:[self chevRow:@"设置页入口因闪退被自动关闭，点此重新启用" tap:^{
      [NSUserDefaults.standardUserDefaults setBool:NO forKey:kMJSettingsDisabledKey];
      showToast(@"已重新启用，请重启抖音后生效", 2.5);
    }]];
  }
  [drows addObject:[self chevRow:kAuthorID tap:^{ jumpToAuthor(); }]];
  MJCardView *d = [MJCardView cardWithRows:drows];
  _cards = @[a, b, c, d];
  for (MJCardView *x in _cards) [_scroll addSubview:x];
}

- (void)layoutContent {
  CGRect cr = self.contentRect;
  _scroll.frame = cr;
  CGFloat W = cr.size.width, y = 12;
  for (MJCardView *x in _cards) {
    CGFloat h = [x contentHeight];
    x.frame = CGRectMake(16, y, W - 32, h);
    y += h + 12;
  }
  _scroll.contentSize = CGSizeMake(W, y + 20 + self.view.safeAreaInsets.bottom);
}
@end

#pragma mark - 桌宠：会跟着你敲键盘的小黑猫（全部用代码画的，不用图片）

static const CGFloat kPetW = 150, kPetH = 120;

static CAShapeLayer *shapeLayer(UIBezierPath *p, UIColor *fill, UIColor *stroke, CGFloat lw) {
  CAShapeLayer *l = [CAShapeLayer layer];
  l.path = p.CGPath;
  l.fillColor = fill.CGColor;
  l.strokeColor = stroke.CGColor;
  l.lineWidth = lw;
  return l;
}

@interface MJPetView : UIView
- (void)pressChar:(unichar)c;
@end

@implementation MJPetView {
  CALayer *_headG;
  CAShapeLayer *_tail, *_pawL, *_pawR, *_hi;
  CAShapeLayer *_eyeL, *_eyeR;
  NSMutableDictionary<NSString *, NSValue *> *_keys;
  CGRect _space, _ret, _del;
  NSInteger _token;
}

- (instancetype)initWithFrame:(CGRect)f {
  self = [super initWithFrame:CGRectMake(f.origin.x, f.origin.y, kPetW, kPetH)];
  if (!self) return nil;
  self.backgroundColor = UIColor.clearColor;
  UIColor *black = [UIColor colorWithWhite:0.08 alpha:1];

  // 尾巴（会轻轻摇）
  UIBezierPath *tp = [UIBezierPath bezierPath];
  [tp moveToPoint:CGPointMake(100, 90)];
  [tp addCurveToPoint:CGPointMake(128, 56) controlPoint1:CGPointMake(126, 94) controlPoint2:CGPointMake(134, 74)];
  _tail = shapeLayer(tp, nil, black, 7);
  _tail.lineCap = kCALineCapRound;
  _tail.bounds = CGRectMake(0, 0, kPetW, kPetH);
  _tail.anchorPoint = CGPointMake(100.0 / kPetW, 90.0 / kPetH);
  _tail.position = CGPointMake(100, 90);
  [self.layer addSublayer:_tail];
  CABasicAnimation *sway = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
  sway.fromValue = @(-0.10);
  sway.toValue = @(0.16);
  sway.duration = 1.4;
  sway.autoreverses = YES;
  sway.repeatCount = HUGE_VALF;
  sway.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
  [_tail addAnimation:sway forKey:@"sway"];

  // 身体
  [self.layer addSublayer:shapeLayer([UIBezierPath bezierPathWithOvalInRect:CGRectMake(46, 44, 58, 58)], black, black, 0)];

  // 头（脑袋 + 耳朵 + 眼睛 + 胡须），敲键时整体轻轻点一下
  _headG = [CALayer layer];
  _headG.frame = CGRectMake(0, 0, kPetW, kPetH);
  [self.layer addSublayer:_headG];
  UIBezierPath *hp = [UIBezierPath bezierPathWithArcCenter:CGPointMake(75, 38) radius:21 startAngle:0 endAngle:2 * M_PI clockwise:YES];
  UIBezierPath *ear1 = [UIBezierPath bezierPath];
  [ear1 moveToPoint:CGPointMake(55, 30)]; [ear1 addLineToPoint:CGPointMake(56, 10)]; [ear1 addLineToPoint:CGPointMake(71, 20)]; [ear1 closePath];
  UIBezierPath *ear2 = [UIBezierPath bezierPath];
  [ear2 moveToPoint:CGPointMake(95, 30)]; [ear2 addLineToPoint:CGPointMake(94, 10)]; [ear2 addLineToPoint:CGPointMake(79, 20)]; [ear2 closePath];
  [hp appendPath:ear1];
  [hp appendPath:ear2];
  [_headG addSublayer:shapeLayer(hp, black, black, 0)];

  UIColor *eyeC = [UIColor colorWithRed:0.78 green:0.95 blue:0.18 alpha:1];
  CGPoint centers[2] = {CGPointMake(66.5, 37), CGPointMake(83.5, 37)};
  for (int i = 0; i < 2; i++) {
    CAShapeLayer *e = shapeLayer([UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 10, 12)], eyeC, nil, 0);
    e.bounds = CGRectMake(0, 0, 10, 12);
    e.position = centers[i];
    [e addSublayer:shapeLayer([UIBezierPath bezierPathWithOvalInRect:CGRectMake(3.6, 1.5, 2.8, 9)], black, nil, 0)];
    [_headG addSublayer:e];
    if (i == 0) _eyeL = e; else _eyeR = e;
  }
  UIBezierPath *wp = [UIBezierPath bezierPath];
  [wp moveToPoint:CGPointMake(62, 43)]; [wp addLineToPoint:CGPointMake(48, 40)];
  [wp moveToPoint:CGPointMake(62, 46)]; [wp addLineToPoint:CGPointMake(49, 48)];
  [wp moveToPoint:CGPointMake(88, 43)]; [wp addLineToPoint:CGPointMake(102, 40)];
  [wp moveToPoint:CGPointMake(88, 46)]; [wp addLineToPoint:CGPointMake(101, 48)];
  [_headG addSublayer:shapeLayer(wp, nil, [UIColor colorWithWhite:1 alpha:0.55], 0.8)];
  [_headG addSublayer:shapeLayer([UIBezierPath bezierPathWithOvalInRect:CGRectMake(73.5, 42, 3, 2.4)],
                                 [UIColor colorWithRed:0.95 green:0.6 blue:0.65 alpha:1], nil, 0)];

  // 键盘
  CGFloat kx = 22, ky = 84, kw = 108, kh = 32;
  [self.layer addSublayer:shapeLayer([UIBezierPath bezierPathWithRoundedRect:CGRectMake(kx, ky, kw, kh) cornerRadius:4],
      [UIColor colorWithRed:0.97 green:0.95 blue:0.86 alpha:1], [UIColor colorWithWhite:0.35 alpha:0.6], 0.8)];
  _keys = [NSMutableDictionary dictionary];
  UIBezierPath *keysPath = [UIBezierPath bezierPath];
  CGFloat pad = 2.5, gap = 1.4;
  CGFloat rh = (kh - 2 * pad - 3 * gap) / 4;
  CGFloat kwid = (kw - 2 * pad - 9 * gap) / 10;
  // 键盘是给猫用的，所以整个转 180°：空格键那排靠近猫，字母排靠近屏幕外
  CGRect (^R)(CGRect) = ^CGRect(CGRect r) {
    return CGRectMake(kx + kw - (r.origin.x - kx) - r.size.width,
                      ky + kh - (r.origin.y - ky) - r.size.height, r.size.width, r.size.height);
  };
  NSArray *rows = @[@"qwertyuiop", @"asdfghjkl", @"zxcvbnm"];
  CGFloat offs[3] = {0, kwid * 0.5, kwid * 1.0};
  for (int r = 0; r < 3; r++) {
    NSString *row = rows[r];
    CGFloat y = ky + pad + r * (rh + gap);
    CGFloat x = kx + pad + offs[r];
    for (NSUInteger i = 0; i < row.length; i++) {
      CGRect kr = R(CGRectMake(x, y, kwid, rh));
      _keys[[row substringWithRange:NSMakeRange(i, 1)]] = [NSValue valueWithCGRect:kr];
      [keysPath appendPath:[UIBezierPath bezierPathWithRoundedRect:kr cornerRadius:1.2]];
      x += kwid + gap;
    }
    if (r == 2) {
      _del = R(CGRectMake(x, y, kwid * 1.6, rh));
      [keysPath appendPath:[UIBezierPath bezierPathWithRoundedRect:_del cornerRadius:1.2]];
    }
  }
  CGFloat y4 = ky + pad + 3 * (rh + gap);
  CGRect sp0 = CGRectMake(kx + pad + kwid * 2.5, y4, kwid * 5.2, rh);
  CGRect rt0 = CGRectMake(CGRectGetMaxX(sp0) + gap * 2, y4, kwid * 2.0, rh);
  _space = R(sp0);
  _ret = R(rt0);
  [keysPath appendPath:[UIBezierPath bezierPathWithRoundedRect:_space cornerRadius:1.2]];
  [keysPath appendPath:[UIBezierPath bezierPathWithRoundedRect:_ret cornerRadius:1.2]];
  [self.layer addSublayer:shapeLayer(keysPath, UIColor.whiteColor, [UIColor colorWithWhite:0.6 alpha:0.7], 0.4)];

  // 被按下的键（变深）
  _hi = shapeLayer([UIBezierPath bezierPath], [UIColor colorWithWhite:0.12 alpha:1], nil, 0);
  _hi.hidden = YES;
  [self.layer addSublayer:_hi];

  // 小鼠标
  [self.layer addSublayer:shapeLayer([UIBezierPath bezierPathWithOvalInRect:CGRectMake(5, 98, 13, 18)],
      [UIColor colorWithRed:0.97 green:0.95 blue:0.86 alpha:1], [UIColor colorWithWhite:0.4 alpha:0.7], 0.8)];

  // 两只前爪
  UIBezierPath *pp = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(-7, -5, 14, 10)];
  _pawL = shapeLayer(pp, black, [UIColor colorWithWhite:0.3 alpha:1], 0.6);
  _pawR = shapeLayer(pp, black, [UIColor colorWithWhite:0.3 alpha:1], 0.6);
  _pawL.position = CGPointMake(56, 90);
  _pawR.position = CGPointMake(94, 90);
  [self.layer addSublayer:_pawL];
  [self.layer addSublayer:_pawR];

  [self addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
  [self scheduleBlink];
  return self;
}

- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)e {   // 只有猫和键盘能点，空白处不挡下面的内容
  return CGRectContainsPoint(CGRectMake(44, 8, 64, 80), p) || CGRectContainsPoint(CGRectMake(3, 80, 132, 38), p);
}

- (CGRect)rectForChar:(unichar)c {
  if (c == ' ') return _space;
  if (c == '\n' || c == '\r') return _ret;
  if (c == 8) return _del;
  if (c >= 'A' && c <= 'Z') c = c - 'A' + 'a';
  if (c >= 'a' && c <= 'z') {
    NSValue *v = _keys[[NSString stringWithCharacters:&c length:1]];
    if (v) return v.CGRectValue;
  }
  if (c >= '0' && c <= '9') {   // 数字就按最上面一排
    NSString *top = @"qwertyuiop";
    NSUInteger idx = (c == '0') ? 9 : (c - '1');
    NSValue *v = _keys[[top substringWithRange:NSMakeRange(idx, 1)]];
    if (v) return v.CGRectValue;
  }
  return _space;
}

- (void)pressChar:(unichar)c {
  CGRect r = [self rectForChar:c];
  CGPoint p = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
  CAShapeLayer *paw = (p.x < kPetW / 2) ? _pawL : _pawR;
  NSInteger tok = ++_token;

  _hi.path = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:1.2].CGPath;
  _hi.hidden = NO;
  [CATransaction begin];
  [CATransaction setAnimationDuration:0.05];
  paw.position = CGPointMake(p.x, p.y - 1);
  [CATransaction commit];

  CABasicAnimation *bob = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
  bob.toValue = @(2.0);
  bob.duration = 0.06;
  bob.autoreverses = YES;
  [_headG addAnimation:bob forKey:@"bob"];

  __weak MJPetView *w = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.14 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    MJPetView *s = w;
    if (!s || tok != s->_token) return;   // 又按了别的键，就不要抬起来
    s->_hi.hidden = YES;
    [CATransaction begin];
    [CATransaction setAnimationDuration:0.12];
    s->_pawL.position = CGPointMake(56, 90);
    s->_pawR.position = CGPointMake(94, 90);
    [CATransaction commit];
  });
}

- (void)scheduleBlink {
  __weak MJPetView *w = self;
  double delay = 3.0 + arc4random_uniform(30) / 10.0;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    MJPetView *s = w;
    if (!s) return;
    if (s.window && !s.hidden) {
      CABasicAnimation *b = [CABasicAnimation animationWithKeyPath:@"transform.scale.y"];
      b.toValue = @(0.1);
      b.duration = 0.07;
      b.autoreverses = YES;
      [s->_eyeL addAnimation:b forKey:@"blink"];
      [s->_eyeR addAnimation:b forKey:@"blink"];
    }
    [s scheduleBlink];
  });
}

// 按住拖动，位置会记住
- (void)pan:(UIPanGestureRecognizer *)g {
  UIView *sv = self.superview;
  if (!sv) return;
  CGPoint t = [g translationInView:sv];
  [g setTranslation:CGPointZero inView:sv];
  CGPoint c = CGPointMake(self.center.x + t.x, self.center.y + t.y);
  c.x = MAX(kPetW / 2, MIN(sv.bounds.size.width - kPetW / 2, c.x));
  c.y = MAX(kPetH / 2, MIN(sv.bounds.size.height - kPetH / 2, c.y));
  self.center = c;
  if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
    CGFloat fx = (sv.bounds.size.width - kPetW) > 0 ? self.frame.origin.x / (sv.bounds.size.width - kPetW) : 0;
    CGFloat fy = (sv.bounds.size.height - kPetH) > 0 ? self.frame.origin.y / (sv.bounds.size.height - kPetH) : 0;
    [NSUserDefaults.standardUserDefaults setObject:@[@(fx), @(fy)] forKey:kMJPetPosKey];
  }
}
@end

static char kPetAssoc;

static MJPetView *petForHost(UIView *host, BOOL create) {
  MJPetView *p = objc_getAssociatedObject(host, &kPetAssoc);
  if (!p && create) {
    p = [[MJPetView alloc] initWithFrame:CGRectZero];
    p.alpha = 0;
    objc_setAssociatedObject(host, &kPetAssoc, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  return p;
}

static void placePet(MJPetView *pet, UIView *host, UIView *input) {
  CGSize hs = host.bounds.size;
  NSArray *saved = [NSUserDefaults.standardUserDefaults arrayForKey:kMJPetPosKey];
  CGFloat x, y;
  if (saved.count == 2) {
    x = [saved[0] doubleValue] * (hs.width - kPetW);
    y = [saved[1] doubleValue] * (hs.height - kPetH);
  } else {
    CGRect r = input.superview ? [input.superview convertRect:input.frame toView:host] : CGRectZero;
    x = 12;
    y = r.origin.y - kPetH - 14;
  }
  x = MAX(0, MIN(hs.width - kPetW, x));
  y = MAX(host.safeAreaInsets.top, MIN(hs.height - kPetH, y));
  pet.frame = CGRectMake(x, y, kPetW, kPetH);
}

static void mjPetBegin(id input) {
  if (!boolPref(kMJPetKey, YES) || ![input isKindOfClass:UIView.class]) return;
  if ([input respondsToSelector:@selector(isSecureTextEntry)] && [input isSecureTextEntry]) return;   // 密码框不出现
  objc_setAssociatedObject(input, &kLastTextAssoc, [input text] ?: @"", OBJC_ASSOCIATION_COPY_NONATOMIC);
  __weak UIView *w = input;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    UIView *tv = w;
    if (!tv || !tv.isFirstResponder) return;
    UIViewController *vc = pageVCForView(tv);
    UIView *host = vc.isViewLoaded ? vc.view : nil;
    if (!host || !host.window) return;
    if ([vc isKindOfClass:UIAlertController.class] || [vc isKindOfClass:MJBaseVC.class]) return;
    MJPetView *pet = petForHost(host, YES);
    if (pet.superview != host) [host addSubview:pet];
    [host bringSubviewToFront:pet];
    placePet(pet, host, tv);
    pet.hidden = NO;
    [UIView animateWithDuration:0.2 animations:^{ pet.alpha = 1; }];
  });
}

static void mjPetEnd(id input) {
  if (![input isKindOfClass:UIView.class]) return;
  __weak UIView *w = input;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    UIView *tv = w;
    if (!tv || tv.isFirstResponder) return;
    UIViewController *vc = pageVCForView(tv);
    UIView *host = vc.isViewLoaded ? vc.view : nil;
    MJPetView *pet = host ? petForHost(host, NO) : nil;
    if (!pet) return;
    [UIView animateWithDuration:0.2 animations:^{ pet.alpha = 0; } completion:^(BOOL f) {
      if (pet.alpha == 0) pet.hidden = YES;
    }];
  });
}

// 根据输入框里文字的变化，猜出刚才按的是哪个键
static void mjTyped(id tv) {
  if (!boolPref(kMJPetKey, YES) || ![tv isKindOfClass:UIView.class]) return;
  if (![tv isFirstResponder]) return;
  if ([tv respondsToSelector:@selector(isSecureTextEntry)] && [tv isSecureTextEntry]) return;
  NSString *now = [tv text] ?: @"";
  NSString *old = objc_getAssociatedObject(tv, &kLastTextAssoc) ?: @"";
  objc_setAssociatedObject(tv, &kLastTextAssoc, [now copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
  if ([now isEqualToString:old]) return;
  // 找出"新增的那一段"里最后一个字母/数字，就是刚按的键（拼音自动分词时也不会错）
  NSString *pre = [old commonPrefixWithString:now options:0];
  NSString *added = [now substringFromIndex:pre.length];
  NSString *removed = [old substringFromIndex:pre.length];
  unichar c = ' ';                                                   // 汉字/标点/选候选词：当作空格键
  if (added.length == 0 && removed.length > 0) {
    c = 8;                                                           // 删除
  } else {
    for (NSInteger i = (NSInteger)added.length - 1; i >= 0; i--) {
      unichar ch = [added characterAtIndex:i];
      if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) { c = ch; break; }
    }
  }
  UIViewController *vc = pageVCForView(tv);
  UIView *host = vc.isViewLoaded ? vc.view : nil;
  MJPetView *pet = host ? petForHost(host, NO) : nil;
  if (pet && !pet.hidden && pet.alpha > 0) [pet pressChar:c];
}

#pragma mark - 设置页顶部的 MJ 卡片（挂在列表的 tableHeaderView 上，完全不碰抖音自己的数据）

static NSString *const kMJGuardKey = @"mj_settings_guard_ts";
static const CGFloat kRowH = 53.0;
static const CGFloat kTopGap = 12.0;

static void openMJPage(UIResponder *from) {
  UIResponder *r = from;
  while (r && ![r isKindOfClass:UIViewController.class]) r = r.nextResponder;
  UIViewController *vc = (UIViewController *)r;
  if (!vc) return;
  MJPageVC *p = [MJPageVC new];
  p.overrideUserInterfaceStyle = vc.traitCollection.userInterfaceStyle;
  if (vc.navigationController) {
    [vc.navigationController pushViewController:p animated:YES];
  } else {
    p.modalPresentationStyle = UIModalPresentationFullScreen;
    [vc presentViewController:p animated:YES completion:nil];
  }
}

@interface MJHeaderView : UIView
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIImageView *icon;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIImageView *chev;
@property (nonatomic, strong) UIView *wrapped;   // 原来的 tableHeaderView（如果别的插件已经放了一个）
@end

@implementation MJHeaderView
- (instancetype)initWithWidth:(CGFloat)w wrapped:(UIView *)wrapped {
  CGFloat wh = 0;
  if (wrapped) {
    wh = wrapped.frame.size.height;
    if (wh < 1) wh = [wrapped systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height;
  }
  self = [super initWithFrame:CGRectMake(0, 0, w, kTopGap + kRowH + (wrapped ? wh : 4))];
  if (!self) return nil;
  self.backgroundColor = UIColor.clearColor;

  if (wrapped) {
    _wrapped = wrapped;
    wrapped.frame = CGRectMake(0, kTopGap + kRowH, w, wh);
    wrapped.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self addSubview:wrapped];
  }

  _card = [UIView new];
  _card.backgroundColor = cardBG();
  _card.layer.cornerRadius = 12;
  _card.layer.masksToBounds = YES;
  [self addSubview:_card];

  UIImage *img = [UIImage systemImageNamed:@"sparkles"];
  if (!img) img = [UIImage systemImageNamed:@"star"];
  _icon = [[UIImageView alloc] initWithImage:img];
  _icon.tintColor = UIColor.labelColor;
  _icon.contentMode = UIViewContentModeScaleAspectFit;
  [_card addSubview:_icon];

  _titleLabel = [UILabel new];
  _titleLabel.text = @"MJ特效";
  _titleLabel.font = [UIFont systemFontOfSize:15];
  _titleLabel.textColor = UIColor.labelColor;
  [_card addSubview:_titleLabel];

  _chev = [[UIImageView alloc] initWithImage:
           [UIImage systemImageNamed:@"chevron.right" withConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
  _chev.tintColor = [UIColor colorWithWhite:0.55 alpha:1];
  _chev.contentMode = UIViewContentModeScaleAspectFit;
  [_card addSubview:_chev];

  [_card addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat W = self.bounds.size.width;
  _card.frame = CGRectMake(16, kTopGap, W - 32, kRowH);
  CGFloat cw = _card.bounds.size.width;
  _icon.frame = CGRectMake(17, (kRowH - 20) / 2, 20, 20);
  _titleLabel.frame = CGRectMake(48, 0, cw - 48 - 40, kRowH);
  _chev.frame = CGRectMake(cw - 16 - 8, (kRowH - 14) / 2, 8, 14);
  if (_wrapped) {
    CGRect f = _wrapped.frame;
    f.origin.y = kTopGap + kRowH;
    f.size.width = W;
    _wrapped.frame = f;
  }
}

- (void)tapped { openMJPage(self); }
@end

// 只看 UILabel 的文字（不碰别的属性，避免触发抖音自己的耗时逻辑）
static UIView *findLabelWithText(UIView *root, NSString *text) {
  NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
  NSUInteger idx = 0, budget = 2000;
  while (idx < q.count && budget-- > 0) {
    UIView *v = q[idx++];
    if ([v isKindOfClass:UILabel.class]) {
      UILabel *l = (UILabel *)v;
      NSString *t = l.text ?: l.attributedText.string;
      if (t.length && [t containsString:text]) return v;
    }
    [q addObjectsFromArray:v.subviews];
  }
  return nil;
}

// 保险：装入设置页后 8 秒内如果闪退，下次启动会自动关掉设置入口，避免反复闪退
static void armGuard(void) {
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  [d setDouble:[NSDate date].timeIntervalSince1970 forKey:kMJGuardKey];
  [d synchronize];
  static dispatch_once_t once;
  dispatch_once(&once, ^{   // 切后台、上划关闭都会先走这里；真闪退不会
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
        usingBlock:^(NSNotification *n) {
          [NSUserDefaults.standardUserDefaults removeObjectForKey:kMJGuardKey];
          [NSUserDefaults.standardUserDefaults synchronize];
        }];
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [d removeObjectForKey:kMJGuardKey];
    [d synchronize];
  });
}

static void installHeader(UITableView *tv) {
  UIView *cur = tv.tableHeaderView;
  if ([cur isKindOfClass:MJHeaderView.class]) return;
  if (cur) tv.tableHeaderView = nil;   // 先摘下来，再放进我们的容器里
  MJHeaderView *h = [[MJHeaderView alloc] initWithWidth:tv.bounds.size.width wrapped:cur];
  tv.tableHeaderView = h;
}

#pragma mark - 备用入口：两根手指长按屏幕 1.2 秒，随时打开 MJ 设置

static UIViewController *mjTopVC(UIViewController *vc) {
  for (int i = 0; i < 12 && vc; i++) {
    UIViewController *n = nil;
    if (vc.presentedViewController) n = vc.presentedViewController;
    else if ([vc isKindOfClass:UINavigationController.class]) n = ((UINavigationController *)vc).topViewController;
    else if ([vc isKindOfClass:UITabBarController.class]) n = ((UITabBarController *)vc).selectedViewController;
    if (!n || n == vc) break;
    vc = n;
  }
  return vc;
}

static void openMJPageFromAnywhere(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    UIViewController *top = mjTopVC(keyWin().rootViewController);
    if (!top || [top isKindOfClass:MJBaseVC.class]) return;
    MJPageVC *p = [MJPageVC new];
    p.overrideUserInterfaceStyle = top.traitCollection.userInterfaceStyle;
    UINavigationController *nav = top.navigationController;
    if (!nav && [top isKindOfClass:UINavigationController.class]) nav = (UINavigationController *)top;
    if (nav) {
      [nav pushViewController:p animated:YES];
    } else {
      p.modalPresentationStyle = UIModalPresentationFullScreen;
      [top presentViewController:p animated:YES completion:nil];
    }
  });
}

@interface MJGestureHelper : NSObject <UIGestureRecognizerDelegate>
@end
@implementation MJGestureHelper
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b {
  return YES;
}
- (void)pressed:(UILongPressGestureRecognizer *)g {
  if (g.state != UIGestureRecognizerStateBegan) return;
  [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
  openMJPageFromAnywhere();
}
@end

static char kGestureAssoc;

static void installFallbackGesture(void) {
  UIWindow *w = keyWin();
  if (!w || objc_getAssociatedObject(w, &kGestureAssoc)) return;
  static MJGestureHelper *helper;
  if (!helper) helper = [MJGestureHelper new];
  UILongPressGestureRecognizer *g = [[UILongPressGestureRecognizer alloc] initWithTarget:helper action:@selector(pressed:)];
  g.numberOfTouchesRequired = 2;
  g.minimumPressDuration = 1.2;
  g.cancelsTouchesInView = NO;
  g.delegate = helper;
  [w addGestureRecognizer:g];
  objc_setAssociatedObject(w, &kGestureAssoc, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

#pragma mark - 设置页里的"原生"入口（和抖音自己的设置项是同一种行，不是另一个图层）

static Class gVMClass, gSecClass, gItemClass;
static id gMJSection;
static int gNativeInjected = 0;
static BOOL gNativeHooked = NO;

static Class findSettingClass(NSString *exact, const char *suffix) {
  Class c = NSClassFromString(exact);
  if (c) return c;
  unsigned int cnt = 0;
  Class *list = objc_copyClassList(&cnt);
  Class best = Nil;
  size_t bestLen = (size_t)-1, sl = strlen(suffix);
  for (unsigned int i = 0; i < cnt; i++) {   // 类名前缀换了也能找到
    const char *nm = class_getName(list[i]);
    size_t l = strlen(nm);
    if (l >= sl && strcmp(nm + l - sl, suffix) == 0 && strstr(nm, "Setting") && l < bestLen) {
      best = list[i];
      bestLen = l;
    }
  }
  free(list);
  return best;
}

static id kvGet(id o, NSString *key) {
  if (!o) return nil;
  @try { return [o valueForKey:key]; } @catch (NSException *e) { return nil; }
}
static BOOL kvSet(id o, NSString *key, id val) {
  if (!o || !key.length) return NO;
  NSString *setter = [NSString stringWithFormat:@"set%@%@:", [[key substringToIndex:1] uppercaseString], [key substringFromIndex:1]];
  if (![o respondsToSelector:NSSelectorFromString(setter)]) return NO;
  @try { [o setValue:val forKey:key]; return YES; } @catch (NSException *e) { return NO; }
}

static id mjBuildSection(id refSec, id refItem) {
  if (gMJSection) return gMJSection;
  id item = [[gItemClass alloc] init];
  kvSet(item, @"identifier", @"mj.entry");
  kvSet(item, @"title", @"MJ特效");
  kvSet(item, @"detail", @"");
  // 行的样式照抄旁边抖音自己的设置项，这样每个版本都长得一样
  kvSet(item, @"type", @0);
  kvSet(item, @"cellType", kvGet(refItem, @"cellType") ?: @26);
  kvSet(item, @"colorStyle", kvGet(refItem, @"colorStyle") ?: @2);
  kvSet(item, @"svgIconImageName", @"ic_sapling_outlined");
  kvSet(item, @"isEnable", @YES);
  kvSet(item, @"cellTappedBlock", [^{ openMJPageFromAnywhere(); } copy]);
  id sec = [[gSecClass alloc] init];
  kvSet(sec, @"sectionHeaderTitle", @"");
  kvSet(sec, @"sectionHeaderHeight", @20);
  kvSet(sec, @"type", kvGet(refSec, @"type") ?: @0);
  kvSet(sec, @"itemArray", @[item]);
  gMJSection = sec;
  return sec;
}

static void mjArmGuardOnce(void) {
  static BOOL armed = NO;
  if (armed) return;
  armed = YES;
  armGuard();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ armed = NO; });
}

// 在抖音自己算出来的"设置分组列表"里，往「账号」分组前面插一个 MJ 分组
static NSArray *mjInjectIntoSections(NSArray *orig) {
  if (![orig isKindOfClass:NSArray.class] || !orig.count) return orig;
  if ([NSUserDefaults.standardUserDefaults boolForKey:kMJSettingsDisabledKey]) return orig;
  NSInteger idx = -1;
  id acc = nil;
  BOOL hasGeneral = NO;   // 主设置页一定同时有「账号」和「通用」
  for (id x in orig) if ([kvGet(x, @"sectionHeaderTitle") isEqual:@"通用"]) hasGeneral = YES;
  for (NSUInteger i = 0; i < orig.count; i++) {
    id sec = orig[i];
    NSArray *items = kvGet(sec, @"itemArray");
    if (![items isKindOfClass:NSArray.class]) items = @[];
    for (id it in items) if ([kvGet(it, @"identifier") isEqual:@"mj.entry"]) return orig;   // 已经有了
    if (idx >= 0) continue;
    id title = kvGet(sec, @"sectionHeaderTitle");
    BOOL hit = hasGeneral && [title isKindOfClass:NSString.class] && [title isEqualToString:@"账号"];
    if (!hit) for (id it in items) {
      id t = kvGet(it, @"title");
      if ([t isKindOfClass:NSString.class] && [t containsString:@"账号与安全"]) { hit = YES; break; }
    }
    if (hit) { idx = (NSInteger)i; acc = sec; }
  }
  if (idx < 0) return orig;
  NSArray *accItems = kvGet(acc, @"itemArray");
  id sec = mjBuildSection(acc, [accItems isKindOfClass:NSArray.class] ? accItems.firstObject : nil);
  if (!sec) return orig;
  NSMutableArray *n = [orig mutableCopy];
  [n insertObject:sec atIndex:idx];
  gNativeInjected++;
  mjArmGuardOnce();
  static BOOL logged = NO;
  if (!logged) {
    logged = YES;
    NSMutableArray *ts = [NSMutableArray array];
    for (id x in orig) {
      id t = kvGet(x, @"sectionHeaderTitle");
      [ts addObject:[t isKindOfClass:NSString.class] && [t length] ? t : @"(无标题)"];
    }
    diagLog(@"[设置页] 已插入原生入口，分组=%@", [ts componentsJoinedByString:@"|"]);
  }
  return n;
}

static void mjHookSettingsModel(void) {
  if (gNativeHooked) return;
  gVMClass = findSettingClass(@"AWESettingsViewModel", "SettingsViewModel");
  gSecClass = findSettingClass(@"AWESettingSectionModel", "SettingSectionModel");
  gItemClass = findSettingClass(@"AWESettingItemModel", "SettingItemModel");
  diagLog(@"[设置页类] VM=%@ Section=%@ Item=%@", gVMClass ? NSStringFromClass(gVMClass) : @"没找到",
          gSecClass ? NSStringFromClass(gSecClass) : @"没找到", gItemClass ? NSStringFromClass(gItemClass) : @"没找到");
  if (!gVMClass || !gSecClass || !gItemClass) return;
  Method m = class_getInstanceMethod(gVMClass, @selector(sectionDataArray));
  if (!m) { diagLog(@"[设置页类] %@ 没有 sectionDataArray", NSStringFromClass(gVMClass)); return; }
  gNativeHooked = YES;
  IMP orig = method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^NSArray *(id self_) {
    NSArray *res = ((NSArray * (*)(id, SEL))orig)(self_, @selector(sectionDataArray));
    @try {
      NSArray *inj = mjInjectIntoSections(res);
      if (inj != res) {
        // 把改过的列表写回抖音自己存的那份，免得点击时它去读没改过的旧列表，点到错位的行
        if (!kvSet(self_, @"sectionDataArray", inj)) {
          Ivar iv = class_getInstanceVariable(object_getClass(self_), "_sectionDataArray");
          if (iv) object_setIvar(self_, iv, inj);
        }
      }
      return inj;
    } @catch (NSException *e) {
      return res;
    }
  }));
}

static BOOL gDiagShown = NO;

static void tryInject(UIViewController *vc) {
  @try {
    if ([NSUserDefaults.standardUserDefaults boolForKey:kMJSettingsDisabledKey]) return;
    if (gNativeInjected > 0) return;   // 原生入口已经插进去了，就不用顶部卡片
    if (!vc.isViewLoaded || !vc.view.window) return;
    UIView *a = findLabelWithText(vc.view, @"账号与安全");
    if (!a) return;
    if (!findLabelWithText(vc.view, @"隐私设置")) return;   // 两个都在才认为是设置页

    UIView *p = a;
    while (p && ![p isKindOfClass:UITableView.class]) p = p.superview;
    UITableView *tv = (UITableView *)p;

    if (!tv) {
      if (!gDiagShown) {
        gDiagShown = YES;
        NSMutableString *chain = [NSMutableString string];
        UIView *c = a;
        for (int i = 0; c && i < 7; i++, c = c.superview)
          [chain appendFormat:@"%@%s", NSStringFromClass(c.class), c.superview ? " < " : ""];
        showToast([NSString stringWithFormat:@"MJ诊断：设置页不是 UITableView\n页面=%@\n结构=%@",
                   NSStringFromClass(vc.class), chain], 10);
      }
      return;
    }
    if ([tv.tableHeaderView isKindOfClass:MJHeaderView.class]) return;
    armGuard();
    installHeader(tv);
  } @catch (NSException *e) {
  }
}

static void scheduleInject(UIViewController *vc) {
  if ([vc isKindOfClass:UINavigationController.class] || [vc isKindOfClass:UITabBarController.class]) return;
  installFallbackGesture();
  diagLog(@"[页面] %@", NSStringFromClass(vc.class));
  __weak UIViewController *w = vc;
  for (NSNumber *d in @[@0.05, @0.3, @0.8, @1.6]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
      UIViewController *v = w;
      if (v) tryInject(v);
    });
  }
}

static void hookViewDidAppear(void) {
  Method m = class_getInstanceMethod(UIViewController.class, @selector(viewDidAppear:));
  if (!m) return;
  IMP orig = method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^(UIViewController *self_, BOOL animated) {
    ((void (*)(id, SEL, BOOL))orig)(self_, @selector(viewDidAppear:), animated);
    scheduleInject(self_);
  }));
}

#pragma mark - 摸底用的监听（只有打开「收集诊断记录」才会记录）

static BOOL noteInteresting(NSString *name) {
  if (!name.length) return NO;
  for (NSString *p in @[@"UI", @"NS", @"_UI", @"_NS", @"AV", @"CA", @"WK", @"kCF", @"com.apple", @"MP", @"CT", @"SB", @"__"])
    if ([name hasPrefix:p]) return NO;
  for (NSString *p in @[@"AWE", @"IES", @"Aweme", @"BD", @"TT"])   // 抖音自己的通知都记下来
    if ([name hasPrefix:p]) return YES;
  if ([name containsString:@"IM"]) return YES;
  NSString *l = name.lowercaseString;
  for (NSString *k in @[@"message", @"msg", @"chat", @"conversation", @"unread", @"receive", @"push", @"notice"])
    if ([l containsString:k]) return YES;
  return NO;
}

static void diagNote(NSString *name, NSDictionary *info) {
  if (!gDiagOn || !noteInteresting(name)) return;
  static NSMutableDictionary<NSString *, NSNumber *> *last;
  CFTimeInterval now = CACurrentMediaTime();
  @synchronized (gLogLock) {
    if (!last) last = [NSMutableDictionary dictionary];
    if (now - [last[name] doubleValue] < 3.0) return;
    last[name] = @(now);
    if (last.count > 600) [last removeAllObjects];
  }
  diagLog(@"[通知] %@ {%@}", name, diagKeys(info));
}

static void hookNotificationCenter(void) {
  Class c = NSNotificationCenter.class;
  Method m1 = class_getInstanceMethod(c, @selector(postNotification:));
  if (m1) {
    IMP o = method_getImplementation(m1);
    method_setImplementation(m1, imp_implementationWithBlock(^(__unsafe_unretained id s, __unsafe_unretained NSNotification *n) {
      if (gDiagOn) diagNote(n.name, n.userInfo);
      ((void (*)(id, SEL, id))o)(s, @selector(postNotification:), n);
    }));
  }
  Method m2 = class_getInstanceMethod(c, @selector(postNotificationName:object:));
  if (m2) {
    IMP o = method_getImplementation(m2);
    method_setImplementation(m2, imp_implementationWithBlock(^(__unsafe_unretained id s, NSString *name, __unsafe_unretained id obj) {
      if (gDiagOn) diagNote(name, nil);
      ((void (*)(id, SEL, id, id))o)(s, @selector(postNotificationName:object:), name, obj);
    }));
  }
  Method m3 = class_getInstanceMethod(c, @selector(postNotificationName:object:userInfo:));
  if (m3) {
    IMP o = method_getImplementation(m3);
    method_setImplementation(m3, imp_implementationWithBlock(^(__unsafe_unretained id s, NSString *name, __unsafe_unretained id obj, NSDictionary *info) {
      if (gDiagOn) diagNote(name, info);
      ((void (*)(id, SEL, id, id, id))o)(s, @selector(postNotificationName:object:userInfo:), name, obj, info);
    }));
  }
}

static NSMutableSet<NSString *> *gHookedDelegates;

// 抖音在前台收到系统推送时会走这里；顺便试着把"好友私信"认出来
static void hookNotificationDelegate(void) {
  @try {
    id d = UNUserNotificationCenter.currentNotificationCenter.delegate;
    if (!d) return;
    Class c = object_getClass(d);
    NSString *cn = NSStringFromClass(c);
    if (!gHookedDelegates) gHookedDelegates = [NSMutableSet set];
    if ([gHookedDelegates containsObject:cn]) return;
    SEL sel = @selector(userNotificationCenter:willPresentNotification:withCompletionHandler:);
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;
    [gHookedDelegates addObject:cn];
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(id self_, id center, id n, id handler) {
      @try { mjHandleForegroundNotification(n); } @catch (NSException *e) {}
      ((void (*)(id, SEL, id, id, id))orig)(self_, sel, center, n, handler);
    }));
    diagLog(@"[已监听推送代理] %@", cn);
  } @catch (NSException *e) {
  }
}

static NSString *labelTexts(UIView *root) {
  NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
  NSMutableArray *texts = [NSMutableArray array];
  NSUInteger idx = 0, budget = 80;
  while (idx < q.count && budget-- > 0 && texts.count < 3) {
    UIView *v = q[idx++];
    if ([v isKindOfClass:UILabel.class]) {
      NSString *t = ((UILabel *)v).text;
      if (t.length) [texts addObject:clip(t, 12)];
    }
    [q addObjectsFromArray:v.subviews];
  }
  return texts.count ? [texts componentsJoinedByString:@" | "] : @"（无文字）";
}

// 看有没有新窗口 / 新视图冒出来（比如收到私信时顶部弹出的提示条）
static void diagPoll(void) {
  static NSMutableSet<NSString *> *seen;
  static BOOL inited = NO;
  if (!seen) seen = [NSMutableSet set];
  if (seen.count > 4000) { [seen removeAllObjects]; inited = NO; }
  for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
    if (![s isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *w in ((UIWindowScene *)s).windows) {
      NSString *wk = [NSString stringWithFormat:@"W%p", w];
      if (![seen containsObject:wk]) {
        [seen addObject:wk];
        if (inited) diagLog(@"[新窗口] %@ level=%.0f", NSStringFromClass(w.class), w.windowLevel);
      }
      NSMutableArray<UIView *> *subs = [NSMutableArray arrayWithArray:w.subviews];
      if (w.rootViewController.isViewLoaded) [subs addObjectsFromArray:w.rootViewController.view.subviews];
      for (UIView *v in subs) {
        NSString *k = [NSString stringWithFormat:@"V%p", v];
        if ([seen containsObject:k]) continue;
        [seen addObject:k];
        if (inited) diagLog(@"[新视图] %@（在 %@ 里）文字：%@",
                            NSStringFromClass(v.class), NSStringFromClass(w.class), labelTexts(v));
      }
    }
  }
  inited = YES;
}

static void hookViewMove(void) {
  Method m = class_getInstanceMethod(UIView.class, @selector(didMoveToWindow));
  if (!m) return;
  IMP orig = method_getImplementation(m);
  method_setImplementation(m, imp_implementationWithBlock(^(__unsafe_unretained UIView *self_) {
    ((void (*)(id, SEL))orig)(self_, @selector(didMoveToWindow));
    if (!gDiagOn || !self_.window) return;
    const char *nm = object_getClassName(self_);
    if (!nm || strncmp(nm, "UI", 2) == 0 || strncmp(nm, "_UI", 3) == 0 || strncmp(nm, "CA", 2) == 0) return;
    static const char *tokens[] = {"anner", "oast", "otice", "otif", "Tip", "essage", "Msg", "emind", "Push", "ubble", "opup", "IM", "Alert"};
    BOOL hit = NO;
    for (size_t i = 0; i < sizeof(tokens) / sizeof(tokens[0]); i++) if (strstr(nm, tokens[i])) { hit = YES; break; }
    if (!hit) return;
    NSString *cn = [NSString stringWithUTF8String:nm];
    static NSMutableDictionary<NSString *, NSNumber *> *last;
    CFTimeInterval now = CACurrentMediaTime();
    @synchronized (gLogLock) {
      if (!last) last = [NSMutableDictionary dictionary];
      if (now - [last[cn] doubleValue] < 2.0) return;
      last[cn] = @(now);
      if (last.count > 400) [last removeAllObjects];
    }
    diagLog(@"[新视图] %@ 文字：%@", cn, labelTexts(self_));
  }));
}

static void mjInstallDiagHooks(void) {
  static BOOL done = NO;
  if (done) return;
  done = YES;
  hookNotificationCenter();
  hookViewMove();
}

__attribute__((constructor))
static void mj_init(void) {
  diagLoad();
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  if ([d doubleForKey:kMJGuardKey] > 0) {   // 上次装入设置页后很快就闪退了
    [d setBool:YES forKey:kMJSettingsDisabledKey];
    [d removeObjectForKey:kMJGuardKey];
    [d synchronize];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      showToast(@"MJ：上次进入设置页后闪退，已自动关闭设置入口（其他功能不受影响）", 4);
    });
  }
  hookSetter(UITextView.class,  @selector(setText:), NO);
  hookSetter(UITextView.class,  @selector(setAttributedText:), YES);
  hookSetter(UITextField.class, @selector(setText:), NO);
  hookSetter(UITextField.class, @selector(setAttributedText:), YES);
  hookViewDidAppear();
  if (gDiagOn) mjInstallDiagHooks();
  mjHookSettingsModel();
  for (NSNumber *t in @[@1, @3, @6, @12, @25]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      mjHookSettingsModel();
      installFallbackGesture();
    });
  }

  // 桌宠：输入框开始/结束编辑、文字变化
  NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
  NSOperationQueue *mq = NSOperationQueue.mainQueue;
  for (NSString *n in @[UITextViewTextDidBeginEditingNotification, UITextFieldTextDidBeginEditingNotification])
    [nc addObserverForName:n object:nil queue:mq usingBlock:^(NSNotification *x) { mjPetBegin(x.object); }];
  for (NSString *n in @[UITextViewTextDidEndEditingNotification, UITextFieldTextDidEndEditingNotification])
    [nc addObserverForName:n object:nil queue:mq usingBlock:^(NSNotification *x) { mjPetEnd(x.object); }];
  for (NSString *n in @[UITextViewTextDidChangeNotification, UITextFieldTextDidChangeNotification])
    [nc addObserverForName:n object:nil queue:mq usingBlock:^(NSNotification *x) { mjTyped(x.object); }];

  // 抖音启动一会儿之后，才会设置好推送代理，所以多试几次
  for (NSNumber *t in @[@3, @8, @20, @45, @90]) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t.doubleValue * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ hookNotificationDelegate(); });
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *tm) {
      if (gDiagOn) diagPoll();
    }];
  });
}
