#import "MBPostStatusView.h"

#import "NSColor+Extras.h"
#import "NSImage+Extras.h"
#import "RFAccount.h"
#import "RFSettings.h"
#import "UUDate.h"

static const CGFloat kHeaderHeight = 52;
static const CGFloat kStepHeight = 23;
static const CGFloat kStepSpacing = 9;
static const NSInteger kMaxRows = 5;

static NSColor* MBStatusTint(NSColor* color)
{
	return [NSColor colorWithName:nil dynamicProvider:^NSColor* (NSAppearance* appearance) {
		NSString* match = [appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
		if ([match isEqual:NSAppearanceNameDarkAqua]) {
			return [color blendedColorWithFraction:0.32 ofColor:[NSColor whiteColor]];
		}
		return color;
	}];
}

static NSColor* MBStatusColor(NSString* state)
{
	if ([state isEqual:@"done"]) {
		return MBStatusTint([NSColor colorWithSRGBRed:0.06 green:0.55 blue:0.36 alpha:1]);
	}
	if ([state isEqual:@"working"]) {
		return [NSColor systemBlueColor];
	}
	if ([state isEqual:@"attention"]) {
		return [NSColor systemOrangeColor];
	}
	return [NSColor secondaryLabelColor];
}

static NSTextField* MBStatusLabel(NSString* text, CGFloat size, NSFontWeight weight)
{
	NSTextField* field = [NSTextField labelWithString:text];
	field.font = [NSFont systemFontOfSize:size weight:weight];
	field.lineBreakMode = NSLineBreakByTruncatingTail;
	field.maximumNumberOfLines = 1;
	return field;
}

@class MBPostStatusStepView;

@interface MBPostStatusView ()
@property (strong, nonatomic) NSTextField* titleField;
@property (strong, nonatomic) NSTextField* subtitleField;
@property (strong, nonatomic) NSTextField* countField;
@property (strong, nonatomic) NSButton* moreButton;
@property (strong, nonatomic) NSArray* steps;
@property (weak, nonatomic) MBPostStatusStepView* selectedStep;
@end

@interface MBPostStatusStepView : NSView
@property (weak, nonatomic) MBPostStatusView* statusView;
@property (strong, nonatomic) NSColor* tint;
@property (strong, nonatomic) NSImageView* icon;
@property (strong, nonatomic) NSTextField* nameField;
@property (strong, nonatomic) NSTextField* detailField;
@property (strong, nonatomic) NSImageView* mark;
@property (assign, nonatomic) BOOL isSource;
@property (assign, nonatomic) BOOL isDone;
@property (copy, nonatomic) NSString* name;
@property (strong, nonatomic) NSURL* destinationURL;
@end

@implementation MBPostStatusStepView

- (instancetype) initWithNode:(NSDictionary *)node
{
	self = [super initWithFrame:NSZeroRect];
	if (self) {
		NSString* service = node[@"service"];
		NSString* state = node[@"state"];
		self.identifier = service;
		self.isSource = [service isEqual:@"blog"] || [service isEqual:@"feed"];
		self.isDone = [state isEqual:@"done"];
		self.name = node[@"name"];
		self.tint = [NSColor mb_colorFromString:node[@"color"]];
		NSString* summary = [NSString stringWithFormat:@"%@ — %@", self.name, node[@"label"]];
		self.toolTip = node[@"description"] ? [summary stringByAppendingFormat:@"\n%@", node[@"description"]] : summary;
		[self setAccessibilityElement:YES];
		[self setAccessibilityRole:NSAccessibilityGroupRole];
		[self setAccessibilityLabel:self.toolTip];

		NSURL* url = [node[@"url"] isKindOfClass:[NSString class]] ? [NSURL URLWithString:node[@"url"]] : nil;
		NSString* scheme = url.scheme.lowercaseString;
		if (url.host.length && ([scheme isEqual:@"https"] || [scheme isEqual:@"http"])) {
			self.destinationURL = url;
			self.toolTip = [self.toolTip stringByAppendingFormat:@"\nDouble-click to open %@", url.absoluteString];
			[self setAccessibilityRole:NSAccessibilityLinkRole];
			[self setAccessibilityURL:url];
		}

		NSImage* image = nil;
		if ([service isEqual:@"blog"]) {
			image = [[[RFSettings defaultAccount] cachedProfileImage] rf_roundImage];
		}
		else {
			image = [NSImage imageNamed:[@"status_" stringByAppendingString:service]];
		}
		self.icon = [[NSImageView alloc] init];
		self.icon.imageScaling = NSImageScaleProportionallyUpOrDown;
		self.icon.image = image ?: [NSImage imageWithSystemSymbolName:@"globe" accessibilityDescription:nil];
		if (self.icon.image.isTemplate) {
			self.icon.contentTintColor = MBStatusTint(self.tint);
		}
		[self addSubview:self.icon];

		self.nameField = MBStatusLabel(self.name, 12, NSFontWeightSemibold);
		self.detailField = MBStatusLabel(node[@"label"], 11, NSFontWeightRegular);
		self.detailField.textColor = [NSColor secondaryLabelColor];
		[self addSubview:self.nameField];
		[self addSubview:self.detailField];

		NSDictionary* symbols = @{ @"done": @"checkmark.circle.fill", @"working": @"clock", @"attention": @"exclamationmark.triangle.fill" };
		self.mark = [[NSImageView alloc] init];
		self.mark.image = [NSImage imageWithSystemSymbolName:symbols[state] ?: @"minus.circle" accessibilityDescription:node[@"label"]];
		self.mark.contentTintColor = MBStatusColor(state);
		[self addSubview:self.mark];
	}
	return self;
}

- (NSView *) hitTest:(NSPoint)point
{
	// Treat the labels and icons as part of the card.
	return [super hitTest:point] ? self : nil;
}

- (BOOL) acceptsFirstMouse:(NSEvent *)event
{
	return YES;
}

- (void) mouseDown:(NSEvent *)event
{
	self.statusView.selectedStep = self;
}

- (void) mouseUp:(NSEvent *)event
{
	NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
	if (event.clickCount == 2 && self.destinationURL && NSPointInRect(point, self.bounds)) {
		[[NSWorkspace sharedWorkspace] openURL:self.destinationURL];
	}
}

- (BOOL) accessibilityPerformPress
{
	self.statusView.selectedStep = self;
	return !self.destinationURL || [[NSWorkspace sharedWorkspace] openURL:self.destinationURL];
}

- (void) layout
{
	[super layout];

	CGFloat w = NSWidth(self.bounds);
	CGFloat mid_y = NSMidY(self.bounds);
	BOOL narrow = self.isSource && w < 140;
	CGFloat icon_size = self.isSource && !narrow ? 21 : 14;
	self.icon.frame = NSMakeRect(9, floor(mid_y - icon_size / 2), icon_size, icon_size);
	self.mark.frame = NSMakeRect(w - 23, floor(mid_y - 7.5), 15, 15);

	if (narrow) {
		self.icon.frame = NSMakeRect(w / 2 - 19, mid_y + 2, 15, 15);
		self.mark.frame = NSMakeRect(w / 2 + 4, mid_y + 2, 15, 15);
		self.nameField.alignment = NSTextAlignmentCenter;
		self.nameField.frame = NSMakeRect(0, mid_y - 18, w, 16);
		self.detailField.hidden = YES;
	}
	else {
		CGFloat x = NSMaxX(self.icon.frame) + 6;
		CGFloat available = NSMinX(self.mark.frame) - x - 4;
		if ([self.name isEqual:@"Micro.blog timeline"]) {
			self.nameField.stringValue = available < 122 ? @"Timeline" : self.name;
		}
		CGFloat detail_width = ceil(self.detailField.intrinsicContentSize.width) + 5;
		BOOL show_detail = self.isSource || (!self.isDone && available > self.nameField.intrinsicContentSize.width + detail_width + 8);
		self.detailField.hidden = !show_detail;
		self.nameField.alignment = NSTextAlignmentLeft;
		if (self.isSource) {
			self.nameField.frame = NSMakeRect(x, mid_y, available, 16);
			self.detailField.frame = NSMakeRect(x, mid_y - 16, available, 15);
		}
		else {
			self.nameField.frame = NSMakeRect(x, mid_y - 8, available, 16);
			self.detailField.frame = NSMakeRect(x + available - detail_width, mid_y - 7.5, detail_width, 15);
		}
	}
}

- (void) drawRect:(NSRect)dirtyRect
{
	BOOL selected = self.statusView.selectedStep == self;
	CGFloat width = selected ? 2.0 : 1.0;
	NSBezierPath* path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, width / 2, width / 2) xRadius:7 yRadius:7];
	path.lineWidth = width;
	[[NSColor controlBackgroundColor] setFill];
	[path fill];
	[[self.tint colorWithAlphaComponent:0.09] setFill];
	[path fill];
	[[self.tint colorWithAlphaComponent:selected ? 1.0 : 0.38] setStroke];
	[path stroke];
}

@end

@implementation MBPostStatusView

@synthesize backButton = _backButton;

- (NSButton *) backButton
{
	if (!_backButton) {
		NSString* label = @"Back to Latest Post";
		NSImageSymbolConfiguration* config = [NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightMedium];
		NSImage* arrow = [[NSImage imageWithSystemSymbolName:@"chevron.backward.circle.fill" accessibilityDescription:label] imageWithSymbolConfiguration:config];
		_backButton = [NSButton buttonWithImage:arrow target:nil action:NULL];
		_backButton.bordered = NO;
		_backButton.contentTintColor = [NSColor secondaryLabelColor];
		_backButton.toolTip = label;
		_backButton.hidden = YES;
	}
	return _backButton;
}

+ (BOOL) isValidStatus:(NSDictionary *)status
{
	if (![status isKindOfClass:[NSDictionary class]] || ![status[@"nodes"] isKindOfClass:[NSArray class]] || [status[@"nodes"] count] < 2) {
		return NO;
	}
	for (NSString* key in @[ @"title", @"hostname", @"posted_at", @"status_url" ]) {
		if (![status[key] isKindOfClass:[NSString class]]) {
			return NO;
		}
	}
	for (NSString* key in @[ @"posted", @"total", @"polling" ]) {
		if (![status[key] isKindOfClass:[NSNumber class]]) {
			return NO;
		}
	}
	if (![status[@"delivery_states"] isKindOfClass:[NSArray class]] || [status[@"delivery_states"] count] > [status[@"nodes"] count] - 2) {
		return NO;
	}
	for (NSDictionary* node in status[@"nodes"]) {
		if (![node isKindOfClass:[NSDictionary class]]) {
			return NO;
		}
		for (NSString* key in @[ @"service", @"name", @"state", @"label", @"color" ]) {
			if (![node[key] isKindOfClass:[NSString class]]) {
				return NO;
			}
		}
	}
	return YES;
}

- (BOOL) isFlipped
{
	return YES;
}

- (void) setSelectedStep:(MBPostStatusStepView *)step
{
	if (_selectedStep == step) {
		return;
	}
	_selectedStep.accessibilitySelected = NO;
	_selectedStep.needsDisplay = YES;
	_selectedStep = step;
	step.accessibilitySelected = YES;
	step.needsDisplay = YES;
}

- (void) setStatus:(NSDictionary *)status
{
	if ([_status isEqual:status]) {
		return;
	}
	NSString* selected_service = [_status[@"status_url"] isEqual:status[@"status_url"]] ? self.selectedStep.identifier : nil;
	self.selectedStep = nil;
	_status = [status copy];
	self.subviews = @[self.backButton];
	self.titleField = nil;
	self.subtitleField = nil;
	self.countField = nil;
	self.steps = nil;
	self.moreButton = nil;
	self.hidden = !status;
	if (status) {
		[self setupHeader];
		[self setupStepsSelectingService:selected_service];
	}
	[self invalidateIntrinsicContentSize];
	self.needsLayout = YES;
	self.needsDisplay = YES;
}

- (void) showMessage:(NSString *)message
{
	self.status = nil;
	self.titleField = MBStatusLabel(message, 13, NSFontWeightRegular);
	[self addSubview:self.titleField];
	self.hidden = NO;
	[self invalidateIntrinsicContentSize];
}

- (void) setupHeader
{
	self.titleField = MBStatusLabel(self.status[@"title"], 13, NSFontWeightSemibold);
	self.titleField.toolTip = self.titleField.stringValue;
	[self addSubview:self.titleField];

	NSDate* date = [NSDate uuDateFromRfc3339String:self.status[@"posted_at"]];
	NSString* timestamp = date ? [NSDateFormatter localizedStringFromDate:date dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterMediumStyle] : @"";
	NSString* subtitle = [NSString stringWithFormat:@"%@ · %@", self.status[@"hostname"], timestamp];
	self.subtitleField = MBStatusLabel(subtitle, 11, NSFontWeightRegular);
	self.subtitleField.toolTip = subtitle;
	self.subtitleField.textColor = [NSColor secondaryLabelColor];
	[self addSubview:self.subtitleField];

	NSString* count = [NSString stringWithFormat:@"%@ of %@ posted", self.status[@"posted"], self.status[@"total"]];
	self.countField = MBStatusLabel(count, 12, NSFontWeightSemibold);
	self.countField.hidden = [self.status[@"total"] integerValue] == 0;
	[self addSubview:self.countField];
}

- (void) openStatus:(id)sender
{
	NSURL* url = [NSURL URLWithString:self.status[@"status_url"] ?: @""];
	if ([url.scheme isEqual:@"https"] && [url.host isEqual:@"micro.blog"]) {
		[[NSWorkspace sharedWorkspace] openURL:url];
	}
}

- (void) setupStepsSelectingService:(NSString *)selectedService
{
	NSArray* nodes = self.status[@"nodes"];
	NSMutableArray* steps = [NSMutableArray array];
	for (NSDictionary* node in nodes) {
		if (nodes.count > kMaxRows + 2 && steps.count == kMaxRows + 1) {
			NSString* title = [NSString stringWithFormat:@"+ %lu more", nodes.count - steps.count];
			self.moreButton = [NSButton buttonWithTitle:title target:self action:@selector(openStatus:)];
			self.moreButton.bordered = NO;
			self.moreButton.font = [NSFont systemFontOfSize:12];
			[self addSubview:self.moreButton];
			break;
		}
		MBPostStatusStepView* step = [[MBPostStatusStepView alloc] initWithNode:node];
		step.statusView = self;
		[steps addObject:step];
		[self addSubview:step];
		if ([step.identifier isEqual:selectedService]) {
			self.selectedStep = step;
		}
	}
	self.steps = steps;
}

- (NSSize) intrinsicContentSize
{
	if (!self.status) {
		return NSMakeSize(NSViewNoIntrinsicMetric, self.titleField ? kHeaderHeight : 0);
	}
	NSInteger rows = self.steps.count - 2 + (self.moreButton ? 1 : 0);
	CGFloat graph_height = MAX(48, rows * (kStepHeight + kStepSpacing) - kStepSpacing);
	return NSMakeSize(NSViewNoIntrinsicMetric, kHeaderHeight + graph_height + 24);
}

- (void) layout
{
	[super layout];
	if (!self.titleField) {
		return;
	}

	CGFloat w = NSWidth(self.bounds);
	BOOL compact = w < 480;
	CGFloat margin = compact ? 10 : 16;
	CGFloat right = w - margin;
	CGFloat left = margin;
	if (!self.backButton.hidden) {
		self.backButton.frame = NSMakeRect(margin - 6, (kHeaderHeight - 30) / 2, 30, 30);
		left += 32;
	}
	if (!self.status) {
		self.titleField.frame = NSMakeRect(left - 2, (kHeaderHeight - 18) / 2, right - left, 18);
		return;
	}

	CGFloat count_y = compact ? 9 : 18;
	CGFloat count_width = self.countField.hidden ? 0 : ceil(self.countField.intrinsicContentSize.width) + 6;
	self.countField.frame = NSMakeRect(right - count_width + 2, count_y, count_width, 16);
	CGFloat dots_width = compact ? 0 : [self.status[@"delivery_states"] count] * 9;
	CGFloat text_width = NSMinX(self.countField.frame) - dots_width - left - 16;
	self.titleField.frame = NSMakeRect(left - 2, 8, text_width, 18);
	self.subtitleField.frame = NSMakeRect(left - 2, 28, compact ? right - left : text_width, 16);

	CGFloat mid_y = floor((NSHeight(self.bounds) + kHeaderHeight) / 2);
	CGFloat gap = floor(MAX(18, MIN(w * 0.07, (w - 400) * 0.2)));
	CGFloat usable = w - 2 * margin;
	NSInteger destinations = self.steps.count - 2;
	CGFloat destination_width = MAX(190, usable * 0.35);
	CGFloat source_width = destinations ? MAX(78, floor((usable - 2 * gap - destination_width) / 2)) : floor((usable - gap) / 2);
	[self.steps[0] setFrame:NSMakeRect(margin, mid_y - 24, source_width, 48)];
	[self.steps[1] setFrame:NSMakeRect(margin + source_width + gap, mid_y - 24, source_width, 48)];

	CGFloat x = margin + 2 * (source_width + gap);
	CGFloat y = destinations > 1 ? kHeaderHeight + 12 : mid_y - floor(kStepHeight / 2);
	for (NSInteger i = 2; i < self.steps.count; i++) {
		[self.steps[i] setFrame:NSMakeRect(x, y, w - margin - x, kStepHeight)];
		y += kStepHeight + kStepSpacing;
	}
	self.moreButton.frame = NSMakeRect(x, y, w - margin - x, kStepHeight);
	self.needsDisplay = YES;
}

- (void) drawRect:(NSRect)dirtyRect
{
	if (!self.titleField) {
		return;
	}
	[[NSColor controlBackgroundColor] setFill];
	NSRectFill(self.bounds);
	[[NSColor separatorColor] setFill];
	NSRectFill(NSMakeRect(0, NSHeight(self.bounds) - 1, NSWidth(self.bounds), 1));
	if (!self.status) {
		return;
	}
	NSRectFill(NSMakeRect(0, kHeaderHeight - 1, NSWidth(self.bounds), 1));

	if (NSWidth(self.bounds) >= 480) {
		NSArray* states = self.status[@"delivery_states"];
		CGFloat x = NSMinX(self.countField.frame) - states.count * 9 - 6;
		for (NSString* state in states) {
			[MBStatusColor(state) setFill];
			[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x, 23, 6, 6)] fill];
			x += 9;
		}
	}

	[[[NSColor labelColor] colorWithAlphaComponent:0.10] setFill];
	for (CGFloat y = kHeaderHeight + 7; y < NSHeight(self.bounds) - 2; y += 13) {
		for (CGFloat x = 7; x < NSWidth(self.bounds); x += 13) {
			[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x, y, 1.5, 1.5)] fill];
		}
	}

	for (NSInteger i = 1; i < self.steps.count; i++) {
		MBPostStatusStepView* source = self.steps[i == 1 ? 0 : 1];
		MBPostStatusStepView* target = self.steps[i];
		NSPoint start = NSMakePoint(NSMaxX(source.frame), NSMidY(source.frame));
		NSPoint end = NSMakePoint(NSMinX(target.frame), NSMidY(target.frame));
		CGFloat mid_x = (start.x + end.x) / 2;
		NSBezierPath* path = [NSBezierPath bezierPath];
		[path moveToPoint:start];
		[path curveToPoint:end controlPoint1:NSMakePoint(mid_x, start.y) controlPoint2:NSMakePoint(mid_x, end.y)];
		path.lineWidth = 1.5;
		[target.mark.contentTintColor setStroke];
		[path stroke];
	}
}

@end
