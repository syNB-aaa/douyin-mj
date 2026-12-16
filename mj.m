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
    NSURL *u = videoURL((int)arc4random_uniform(2));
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
  UILabel *_l1, *_l2, *_red;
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

  _red = [UILabel new];
  _red.text = @"此插件完全免费公益，如果你是购买的请立即退款";
  _red.font = [UIFont systemFontOfSize:12];
  _red.textColor = [UIColor colorWithRed:0.91 green:0.33 blue:0.27 alpha:1];
  _red.numberOfLines = 0;
  [self.view addSubview:_red];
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
  _card2.frame = CGRectMake(16, y, W - 32, rowH);
  _l2.frame = CGRectMake(17, 0, W - 32 - 17 - 40, rowH);
  _chev.frame = CGRectMake(_card2.bounds.size.width - 16 - 8, (rowH - 14) / 2, 8, 14);
  y += rowH + 8;
  CGSize rs = [_red sizeThatFits:CGSizeMake(W - 64, CGFLOAT_MAX)];
  _red.frame = CGRectMake(32, y, W - 64, rs.height);
}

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

#pragma mark - 设置页里的 MJ 卡片（一行 cell）

@interface MJSettingCell : UITableViewCell
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIImageView *icon;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIImageView *chev;
@end

@implementation MJSettingCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid {
  self = [super initWithStyle:style reuseIdentifier:rid];
  if (!self) return nil;
  self.backgroundColor = UIColor.clearColor;
  self.contentView.backgroundColor = UIColor.clearColor;
  self.selectionStyle = UITableViewCellSelectionStyleNone;

  _card = [UIView new];
  _card.backgroundColor = cardBG();
  _card.layer.cornerRadius = 12;
  _card.layer.masksToBounds = YES;
  [self.contentView addSubview:_card];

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
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  CGFloat W = self.contentView.bounds.size.width, H = self.contentView.bounds.size.height;
  CGFloat inset = self.frame.origin.x > 8 ? 0 : 16;   // 表格自己已经留边就不再留
  _card.frame = CGRectMake(inset, 0, W - 2 * inset, H);
  CGFloat cw = _card.bounds.size.width;
  _icon.frame = CGRectMake(17, (H - 20) / 2, 20, 20);
  _titleLabel.frame = CGRectMake(48, 0, cw - 48 - 40, H);
  _chev.frame = CGRectMake(cw - 16 - 8, (H - 14) / 2, 8, 14);
}
@end

#pragma mark - 往设置列表里"插入一个分组"的代理（不改抖音自己的数据，所以不会被插件收纳）

static const CGFloat kRowH = 53.0;
static const CGFloat kGap = 12.0;

static NSIndexPath *origPath(NSIndexPath *ip, NSInteger S) {
  return ip.section > S ? [NSIndexPath indexPathForRow:ip.row inSection:ip.section - 1] : ip;
}
static NSInteger origSec(NSInteger s, NSInteger S) { return s > S ? s - 1 : s; }

static void setZeroReturn(NSInvocation *inv) {
  NSUInteger len = inv.methodSignature.methodReturnLength;
  if (!len) return;
  void *buf = calloc(1, len);
  [inv setReturnValue:buf];
  free(buf);
}

static NSSet<NSString *> *specialNames(void) {
  static NSSet *s;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    s = [NSSet setWithArray:@[
      @"numberOfSectionsInTableView:",
      @"tableView:numberOfRowsInSection:",
      @"tableView:cellForRowAtIndexPath:",
      @"tableView:heightForRowAtIndexPath:",
      @"tableView:estimatedHeightForRowAtIndexPath:",
      @"tableView:heightForHeaderInSection:",
      @"tableView:heightForFooterInSection:",
      @"tableView:estimatedHeightForHeaderInSection:",
      @"tableView:estimatedHeightForFooterInSection:",
      @"tableView:viewForHeaderInSection:",
      @"tableView:viewForFooterInSection:",
      @"tableView:didSelectRowAtIndexPath:",
      @"tableView:shouldHighlightRowAtIndexPath:",
      @"tableView:willSelectRowAtIndexPath:",
    ]];
  });
  return s;
}

@interface MJTableProxy : NSObject
@property (nonatomic, weak) id target;
@property (nonatomic, weak) UITableView *table;
@property (nonatomic, assign) NSInteger sec;
@property (nonatomic, strong) NSMutableArray *hold;
@end

@implementation MJTableProxy

- (BOOL)respondsToSelector:(SEL)sel {
  if ([specialNames() containsObject:NSStringFromSelector(sel)]) return YES;
  return [self.target respondsToSelector:sel] || [super respondsToSelector:sel];
}
- (BOOL)conformsToProtocol:(Protocol *)p {
  return [self.target conformsToProtocol:p] || [super conformsToProtocol:p];
}
- (BOOL)isKindOfClass:(Class)c {
  return [self.target isKindOfClass:c] || [super isKindOfClass:c];
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
  NSMethodSignature *s = [self.target methodSignatureForSelector:sel];
  if (s) return s;
  struct objc_method_description d = protocol_getMethodDescription(@protocol(UITableViewDataSource), sel, NO, YES);
  if (!d.name) d = protocol_getMethodDescription(@protocol(UITableViewDataSource), sel, YES, YES);
  if (!d.name) d = protocol_getMethodDescription(@protocol(UITableViewDelegate), sel, NO, YES);
  if (d.name && d.types) return [NSMethodSignature signatureWithObjCTypes:d.types];
  return [super methodSignatureForSelector:sel];
}

- (id)keep:(id)o {
  if (!self.hold) self.hold = [NSMutableArray array];
  if (o) [self.hold addObject:o];
  while (self.hold.count > 32) [self.hold removeObjectAtIndex:0];
  return o;
}

- (UITableViewCell *)mjCell {
  static NSString *rid = @"mj.settings.cell";
  UITableViewCell *c = [self.table dequeueReusableCellWithIdentifier:rid];
  if (!c) c = [[MJSettingCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:rid];
  return c;
}

- (void)openMJPage {
  UIResponder *r = self.table;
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

- (void)forwardInvocation:(NSInvocation *)inv {
  SEL sel = inv.selector;
  NSString *name = NSStringFromSelector(sel);
  id tgt = self.target;
  UITableView *tv = self.table;
  NSInteger S = self.sec;
  BOOL tr = [tgt respondsToSelector:sel];

  if ([name isEqualToString:@"numberOfSectionsInTableView:"]) {
    NSInteger n = 1;
    if (tr) n = ((NSInteger (*)(id, SEL, id))objc_msgSend)(tgt, sel, tv);
    n += 1;
    [inv setReturnValue:&n];
    return;
  }
  if ([name isEqualToString:@"tableView:numberOfRowsInSection:"]) {
    NSInteger sec = 0;
    [inv getArgument:&sec atIndex:3];
    NSInteger n = 1;
    if (sec != S) n = tr ? ((NSInteger (*)(id, SEL, id, NSInteger))objc_msgSend)(tgt, sel, tv, origSec(sec, S)) : 0;
    [inv setReturnValue:&n];
    return;
  }
  if ([name isEqualToString:@"tableView:cellForRowAtIndexPath:"]) {
    __unsafe_unretained NSIndexPath *ip = nil;
    [inv getArgument:&ip atIndex:3];
    UITableViewCell *cell = nil;
    if (ip.section == S) cell = [self mjCell];
    else if (tr) cell = ((id (*)(id, SEL, id, id))objc_msgSend)(tgt, sel, tv, origPath(ip, S));
    [self keep:cell];
    __unsafe_unretained id out = cell;
    [inv setReturnValue:&out];
    return;
  }
  if ([name isEqualToString:@"tableView:heightForRowAtIndexPath:"] ||
      [name isEqualToString:@"tableView:estimatedHeightForRowAtIndexPath:"]) {
    __unsafe_unretained NSIndexPath *ip = nil;
    [inv getArgument:&ip atIndex:3];
    BOOL est = [name containsString:@"estimated"];
    CGFloat h;
    if (ip.section == S) h = kRowH;
    else if (tr) h = ((CGFloat (*)(id, SEL, id, id))objc_msgSend)(tgt, sel, tv, origPath(ip, S));
    else h = est ? tv.estimatedRowHeight : tv.rowHeight;
    [inv setReturnValue:&h];
    return;
  }
  if ([name isEqualToString:@"tableView:heightForHeaderInSection:"] ||
      [name isEqualToString:@"tableView:estimatedHeightForHeaderInSection:"] ||
      [name isEqualToString:@"tableView:heightForFooterInSection:"] ||
      [name isEqualToString:@"tableView:estimatedHeightForFooterInSection:"]) {
    NSInteger sec = 0;
    [inv getArgument:&sec atIndex:3];
    BOOL header = [name containsString:@"Header"];
    BOOL est = [name containsString:@"estimated"];
    CGFloat h;
    if (sec == S) h = header ? kGap : CGFLOAT_MIN;
    else if (tr) h = ((CGFloat (*)(id, SEL, id, NSInteger))objc_msgSend)(tgt, sel, tv, origSec(sec, S));
    else if (header) h = est ? tv.estimatedSectionHeaderHeight : tv.sectionHeaderHeight;
    else h = est ? tv.estimatedSectionFooterHeight : tv.sectionFooterHeight;
    [inv setReturnValue:&h];
    return;
  }
  if ([name isEqualToString:@"tableView:viewForHeaderInSection:"] ||
      [name isEqualToString:@"tableView:viewForFooterInSection:"]) {
    NSInteger sec = 0;
    [inv getArgument:&sec atIndex:3];
    UIView *v = nil;
    if (sec == S) { v = [UIView new]; v.backgroundColor = UIColor.clearColor; }
    else if (tr) v = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(tgt, sel, tv, origSec(sec, S));
    [self keep:v];
    __unsafe_unretained id out = v;
    [inv setReturnValue:&out];
    return;
  }
  if ([name isEqualToString:@"tableView:didSelectRowAtIndexPath:"]) {
    __unsafe_unretained NSIndexPath *ip = nil;
    [inv getArgument:&ip atIndex:3];
    if (ip.section == S) {
      [tv deselectRowAtIndexPath:ip animated:YES];
      [self openMJPage];
    } else if (tr) {
      ((void (*)(id, SEL, id, id))objc_msgSend)(tgt, sel, tv, origPath(ip, S));
    }
    return;
  }
  if ([name isEqualToString:@"tableView:shouldHighlightRowAtIndexPath:"]) {
    __unsafe_unretained NSIndexPath *ip = nil;
    [inv getArgument:&ip atIndex:3];
    BOOL b = YES;
    if (ip.section != S && tr) b = ((BOOL (*)(id, SEL, id, id))objc_msgSend)(tgt, sel, tv, origPath(ip, S));
    [inv setReturnValue:&b];
    return;
  }
  if ([name isEqualToString:@"tableView:willSelectRowAtIndexPath:"]) {
    __unsafe_unretained NSIndexPath *ip = nil;
    [inv getArgument:&ip atIndex:3];
    NSIndexPath *res = ip;
    if (ip.section != S && tr) {
      NSIndexPath *r = ((id (*)(id, SEL, id, id))objc_msgSend)(tgt, sel, tv, origPath(ip, S));
      if (r && r.section >= S) r = [NSIndexPath indexPathForRow:r.row inSection:r.section + 1];
      res = r;
    }
    [self keep:res];
    __unsafe_unretained id out = res;
    [inv setReturnValue:&out];
    return;
  }

  // 其它所有方法：把带 indexPath / section 的参数换算回抖音自己的编号，再原样转给抖音
  NSMethodSignature *sig = inv.methodSignature;
  NSMutableArray *keepArgs = [NSMutableArray array];
  BOOL ours = NO;
  for (NSUInteger i = 2; i < sig.numberOfArguments; i++) {
    const char *t = [sig getArgumentTypeAtIndex:i];
    if (t[0] == '@') {
      __unsafe_unretained id a = nil;
      [inv getArgument:&a atIndex:i];
      if ([a isKindOfClass:NSIndexPath.class]) {
        NSIndexPath *ip = a;
        if (ip.section == S) { ours = YES; break; }
        if (ip.section > S) {
          NSIndexPath *n = origPath(ip, S);
          [keepArgs addObject:n];
          [inv setArgument:&n atIndex:i];
        }
      }
    } else if ((t[0] == 'q' || t[0] == 'Q') && i == sig.numberOfArguments - 1 &&
               ([name hasSuffix:@"InSection:"] || [name hasSuffix:@"forSection:"])) {
      NSInteger sec = 0;
      [inv getArgument:&sec atIndex:i];
      if (sec == S) { ours = YES; break; }
      if (sec > S) { sec -= 1; [inv setArgument:&sec atIndex:i]; }
    }
  }
  if (ours || !tr) { setZeroReturn(inv); return; }
  [inv invokeWithTarget:tgt];
}
@end

#pragma mark - 找到设置页并安装

static char kProxyKey;

static BOOL isProxy(id o) { return o && object_getClass(o) == MJTableProxy.class; }

static BOOL viewHasText(UIView *v, NSString *text) {
  NSString *t = nil;
  if ([v isKindOfClass:UILabel.class]) {
    UILabel *l = (UILabel *)v;
    t = l.text ?: l.attributedText.string;
  }
  if (!t.length) t = v.accessibilityLabel;
  return t.length && [t containsString:text];
}

static UIView *findViewWithText(UIView *root, NSString *text) {
  NSMutableArray<UIView *> *q = [NSMutableArray arrayWithObject:root];
  NSUInteger idx = 0, budget = 3000;
  while (idx < q.count && budget-- > 0) {
    UIView *v = q[idx++];
    if (viewHasText(v, text)) return v;
    [q addObjectsFromArray:v.subviews];
  }
  return nil;
}

static void installProxy(UITableView *tv, NSInteger S) {
  if (isProxy(tv.dataSource)) return;
  id ds = tv.dataSource, dl = tv.delegate;
  MJTableProxy *p1 = [MJTableProxy new];
  p1.target = ds; p1.table = tv; p1.sec = S;
  MJTableProxy *p2 = p1;
  if (dl && dl != ds) {
    p2 = [MJTableProxy new];
    p2.target = dl; p2.table = tv; p2.sec = S;
  }
  objc_setAssociatedObject(tv, &kProxyKey, @[p1, p2], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  tv.dataSource = (id)p1;
  tv.delegate = (id)p2;
  [tv reloadData];
}

static BOOL gDiagShown = NO;

static void tryInject(UIViewController *vc) {
  @try {
    if (!vc.isViewLoaded || !vc.view.window) return;
    UIView *label = findViewWithText(vc.view, @"账号与安全");
    if (!label) return;

    UIView *p = label;
    while (p && ![p isKindOfClass:UITableViewCell.class]) p = p.superview;
    UITableViewCell *cell = (UITableViewCell *)p;
    UIView *q = cell.superview;
    while (q && ![q isKindOfClass:UITableView.class]) q = q.superview;
    UITableView *tv = (UITableView *)q;

    if (!cell || !tv) {
      if (!gDiagShown) {
        gDiagShown = YES;
        NSMutableString *chain = [NSMutableString string];
        UIView *c = label;
        for (int i = 0; c && i < 7; i++, c = c.superview)
          [chain appendFormat:@"%@%s", NSStringFromClass(c.class), c.superview ? " < " : ""];
        showToast([NSString stringWithFormat:@"MJ诊断：设置页不是 UITableView\n页面=%@\n结构=%@",
                   NSStringFromClass(vc.class), chain], 10);
      }
      return;
    }
    NSIndexPath *ip = [tv indexPathForCell:cell];
    if (!ip) return;
    installProxy(tv, ip.section);
  } @catch (NSException *e) {
  }
}

static void scheduleInject(UIViewController *vc) {
  if ([vc isKindOfClass:UINavigationController.class] || [vc isKindOfClass:UITabBarController.class]) return;
  __weak UIViewController *w = vc;
  for (NSNumber *d in @[@0.12, @0.5, @1.2]) {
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
  hookSetter(UITextView.class,  @selector(setText:), NO);
  hookSetter(UITextView.class,  @selector(setAttributedText:), YES);
  hookSetter(UITextField.class, @selector(setText:), NO);
  hookSetter(UITextField.class, @selector(setAttributedText:), YES);
  hookViewDidAppear();
}
