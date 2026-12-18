// MJ 特效插件
// 1) 私信里发送 "MJ" → 在聊天页上随机播放一段蜘蛛侠视频（特效挂在聊天页上，左滑返回会跟着页面滑走）
// 2) 抖音「设置」页里增加一张 MJ 特效卡片：开关 + 作者抖音号（点击跳转搜索）
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include "videos.h"   // 内嵌的两个视频（kVideo0 / kVideo1）

static NSString *const kMJEnabledKey = @"mj_effect_enabled";
static NSString *const kAuthorID = @"syNB666chi78";

static BOOL mjEnabled(void) {
  id v = [NSUserDefaults.standardUserDefaults objectForKey:kMJEnabledKey];
  return v ? [v boolValue] : YES;   // 默认开启
}

// 「荡过去发爱心」那段的概率（0~100，默认 50）；「倒挂说 Hi」的概率 = 100 - 它
static NSString *const kMJProbSwingKey = @"mj_prob_swing";
static NSInteger mjProbSwing(void) {
  id v = [NSUserDefaults.standardUserDefaults objectForKey:kMJProbSwingKey];
  NSInteger p = v ? [v integerValue] : 50;
  return MAX(0, MIN(100, p));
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

#pragma mark - 特效播放（挂在聊天页的 view 上）

@interface MJOverlay : NSObject
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItemVideoOutput *output;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) CIContext *ctx;
@property (nonatomic, strong) UIView *view;
@end

static MJOverlay *gCurrent;

@implementation MJOverlay

- (void)startWithURL:(NSURL *)url host:(UIView *)host {
  UIView *parent = host;
  if (!parent) parent = keyWin();
  if (!parent) { gCurrent = nil; return; }

  AVAudioSession *as = [AVAudioSession sharedInstance];
  [as setCategory:AVAudioSessionCategoryPlayback
      withOptions:AVAudioSessionCategoryOptionMixWithOthers error:nil];
  [as setActive:YES error:nil];

  AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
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

  // 关闭色彩管理，让遮罩的灰度值原样当作透明度
  self.ctx = [CIContext contextWithOptions:@{kCIContextWorkingColorSpace: [NSNull null]}];
  self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
  [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];

  [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(finish)
      name:AVPlayerItemDidPlayToEndTimeNotification object:item];
  __weak MJOverlay *wself = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [wself finish];
  });
  [self.player play];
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

  // 左半 = 遮罩（白色处显示），右半 = 彩色画面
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

// 找到"聊天页"：输入框所在的页面（页面栈里直接那一层）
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

static void playFromView(UIView *src) {
  if (!mjEnabled()) return;
  __weak UIView *w = src;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (gCurrent) return;
    NSURL *u = videoURL(((NSInteger)arc4random_uniform(100) < mjProbSwing()) ? 0 : 1);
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
    NSString *t = [old stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (now.length == 0 && [t caseInsensitiveCompare:@"MJ"] == NSOrderedSame) playFromView(self_);
  }));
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

#pragma mark - MJ 设置页

@interface MJPageVC : UIViewController
@end

@implementation MJPageVC {
  UIButton *_back;
  UILabel *_title;
  UIView *_card1, *_card2;
  UILabel *_l1, *_l2;
  UIView *_probCard, *_sep;
  UILabel *_pl1, *_pl2, *_pc1, *_pc2;
  UITextField *_pf1, *_pf2;
  UISwitch *_sw;
  UIImageView *_chev;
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
  _title.text = @"MJ特效";
  _title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
  _title.textColor = UIColor.labelColor;
  _title.textAlignment = NSTextAlignmentCenter;
  [self.view addSubview:_title];

  _card1 = [UIView new];
  _card1.backgroundColor = cardBG();
  _card1.layer.cornerRadius = 12;
  [self.view addSubview:_card1];
  _l1 = [UILabel new];
  _l1.text = @"MJ特效";
  _l1.font = [UIFont systemFontOfSize:15];
  _l1.textColor = UIColor.labelColor;
  [_card1 addSubview:_l1];
  _sw = [UISwitch new];
  _sw.onTintColor = [UIColor colorWithRed:0.42 green:0.87 blue:0.55 alpha:1];
  _sw.on = mjEnabled();
  [_sw addTarget:self action:@selector(switched:) forControlEvents:UIControlEventValueChanged];
  [_card1 addSubview:_sw];

  _card2 = [UIView new];
  _card2.backgroundColor = cardBG();
  _card2.layer.cornerRadius = 12;
  [self.view addSubview:_card2];
  _l2 = [UILabel new];
  _l2.text = kAuthorID;
  _l2.font = [UIFont systemFontOfSize:15];
  _l2.textColor = UIColor.labelColor;
  [_card2 addSubview:_l2];
  _chev = [[UIImageView alloc] initWithImage:
           [UIImage systemImageNamed:@"chevron.right" withConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightSemibold]]];
  _chev.tintColor = [UIColor colorWithWhite:0.55 alpha:1];
  _chev.contentMode = UIViewContentModeScaleAspectFit;
  [_card2 addSubview:_chev];
  [_card2 addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapAuthor)]];

  _probCard = [UIView new];
  _probCard.backgroundColor = cardBG();
  _probCard.layer.cornerRadius = 12;
  [self.view addSubview:_probCard];
  _pl1 = [self probLabel:@"荡过去发爱心"];
  _pl2 = [self probLabel:@"倒挂说 Hi"];
  _pc1 = [self probLabel:@"%"];
  _pc2 = [self probLabel:@"%"];
  _pf1 = [self probField];
  _pf2 = [self probField];
  _sep = [UIView new];
  _sep.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.25];
  for (UIView *v in @[_pl1, _pl2, _pc1, _pc2, _pf1, _pf2, _sep]) [_probCard addSubview:v];
  [self loadProbFields];

  UITapGestureRecognizer *dismiss = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKB)];
  dismiss.cancelsTouchesInView = NO;
  [self.view addGestureRecognizer:dismiss];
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
  CGFloat W = self.view.bounds.size.width;
  CGFloat top = self.view.safeAreaInsets.top;
  _back.frame = CGRectMake(8, top, 44, 44);
  _title.frame = CGRectMake(60, top, W - 120, 44);
  CGFloat y = top + 44 + 12;
  CGFloat rowH = 53;
  _card1.frame = CGRectMake(16, y, W - 32, rowH);
  _l1.frame = CGRectMake(17, 0, W - 32 - 17 - 80, rowH);
  _sw.center = CGPointMake(_card1.bounds.size.width - 16 - _sw.bounds.size.width / 2, rowH / 2);
  y += rowH + 12;
  _probCard.frame = CGRectMake(16, y, W - 32, rowH * 2);
  CGFloat pw = _probCard.bounds.size.width;
  _pl1.frame = CGRectMake(17, 0, pw - 17 - 100, rowH);
  _pl2.frame = CGRectMake(17, rowH, pw - 17 - 100, rowH);
  _pc1.frame = CGRectMake(pw - 16 - 16, 0, 16, rowH);
  _pc2.frame = CGRectMake(pw - 16 - 16, rowH, 16, rowH);
  _pf1.frame = CGRectMake(pw - 16 - 16 - 64, 0, 62, rowH);
  _pf2.frame = CGRectMake(pw - 16 - 16 - 64, rowH, 62, rowH);
  _sep.frame = CGRectMake(17, rowH - 0.25, pw - 17, 0.5);
  y += rowH * 2 + 12;
  _card2.frame = CGRectMake(16, y, W - 32, rowH);
  _l2.frame = CGRectMake(17, 0, W - 32 - 17 - 40, rowH);
  _chev.frame = CGRectMake(_card2.bounds.size.width - 16 - 8, (rowH - 14) / 2, 8, 14);
}

- (UILabel *)probLabel:(NSString *)t {
  UILabel *l = [UILabel new];
  l.text = t;
  l.font = [UIFont systemFontOfSize:15];
  l.textColor = UIColor.labelColor;
  return l;
}

- (UITextField *)probField {
  UITextField *f = [UITextField new];
  f.keyboardType = UIKeyboardTypeNumberPad;
  f.textAlignment = NSTextAlignmentRight;
  f.font = [UIFont systemFontOfSize:15];
  f.textColor = UIColor.labelColor;
  UIToolbar *tb = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 320, 44)];
  tb.items = @[
    [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],
    [[UIBarButtonItem alloc] initWithTitle:@"完成" style:UIBarButtonItemStyleDone target:self action:@selector(dismissKB)]
  ];
  [tb sizeToFit];
  f.inputAccessoryView = tb;
  [f addTarget:self action:@selector(probChanged:) forControlEvents:UIControlEventEditingChanged];
  [f addTarget:self action:@selector(probEnded:) forControlEvents:UIControlEventEditingDidEnd];
  return f;
}

- (void)loadProbFields {
  NSInteger p = mjProbSwing();
  _pf1.text = @(p).stringValue;
  _pf2.text = @(100 - p).stringValue;
}

// 改其中一个，另一个自动变成 100 - 它
- (void)probChanged:(UITextField *)f {
  if (f.text.length == 0) return;   // 清空时先不动，等输入完
  UITextField *other = (f == _pf1) ? _pf2 : _pf1;
  NSInteger v = MAX(0, MIN(100, f.text.integerValue));
  f.text = @(v).stringValue;        // 去掉前导 0，超过 100 按 100
  other.text = @(100 - v).stringValue;
  NSInteger swing = (f == _pf1) ? v : 100 - v;
  [NSUserDefaults.standardUserDefaults setInteger:swing forKey:kMJProbSwingKey];
}

- (void)probEnded:(UITextField *)f {
  if (f.text.length == 0) [self loadProbFields];   // 留空就恢复成已保存的值
}

- (void)dismissKB { [self.view endEditing:YES]; }

- (void)switched:(UISwitch *)s {
  [NSUserDefaults.standardUserDefaults setBool:s.isOn forKey:kMJEnabledKey];
}
- (void)tapAuthor { jumpToAuthor(); }
- (void)goBack {
  if (self.navigationController && self.navigationController.viewControllers.count > 1)
    [self.navigationController popViewControllerAnimated:YES];
  else
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

#pragma mark - 设置页顶部的 MJ 卡片（挂在列表的 tableHeaderView 上，完全不碰抖音自己的数据）

static NSString *const kMJSettingsDisabledKey = @"mj_settings_disabled";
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
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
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

static BOOL gDiagShown = NO;

static void tryInject(UIViewController *vc) {
  @try {
    if ([NSUserDefaults.standardUserDefaults boolForKey:kMJSettingsDisabledKey]) return;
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

__attribute__((constructor))
static void mj_init(void) {
  NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
  if ([d doubleForKey:kMJGuardKey] > 0) {   // 上次装入设置页后很快就闪退了
    [d setBool:YES forKey:kMJSettingsDisabledKey];
    [d removeObjectForKey:kMJGuardKey];
    [d synchronize];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      showToast(@"MJ：上次进入设置页后闪退，已自动关闭设置入口（发 MJ 的特效不受影响）", 4);
    });
  }
  hookSetter(UITextView.class,  @selector(setText:), NO);
  hookSetter(UITextView.class,  @selector(setAttributedText:), YES);
  hookSetter(UITextField.class, @selector(setText:), NO);
  hookSetter(UITextField.class, @selector(setAttributedText:), YES);
  hookViewDidAppear();
}
