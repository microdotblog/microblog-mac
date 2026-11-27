//
//  MBAudioPreviewController.m
//  Micro.blog
//

#import "MBAudioPreviewController.h"
#import "RFConstants.h"
#import <AVFoundation/AVFoundation.h>

static NSString* MBAudioTimeString(Float64 seconds)
{
	if (!isfinite(seconds) || seconds < 0) {
		return @"—";
	}

	NSInteger total_seconds = (NSInteger)seconds;
	NSInteger hours = total_seconds / 3600;
	NSInteger minutes = (total_seconds / 60) % 60;
	NSInteger remainder = total_seconds % 60;
	if (hours > 0) {
		return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hours, (long)minutes, (long)remainder];
	}

	return [NSString stringWithFormat:@"%ld:%02ld", (long)minutes, (long)remainder];
}

@interface MBAudioPreviewController ()

@property (strong, nonatomic) AVPlayer* player;
@property (strong, nonatomic) NSTimer* playbackTimer;
@property (assign, nonatomic) BOOL didReachEnd;
@property (strong, nonatomic) NSButton* playButton;
@property (strong, nonatomic) NSImage* playImage;
@property (strong, nonatomic) NSImage* pauseImage;
@property (strong, nonatomic) NSSlider* positionSlider;
@property (strong, nonatomic) NSTextField* elapsedField;
@property (strong, nonatomic) NSTextField* durationField;
@property (strong, nonatomic) NSTextField* statusField;

@end

@implementation MBAudioPreviewController

- (instancetype) initWithURL:(NSURL *)url
{
	NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 460, 80)
		styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable)
		backing:NSBackingStoreBuffered defer:NO];
	self = [super initWithWindow:window];
	if (self) {
		window.title = url.lastPathComponent.length > 0 ? url.lastPathComponent : @"Audio Preview";
		window.releasedWhenClosed = NO;
		window.delegate = self;
		[window center];

		[self setupControlsInView:window.contentView];
		window.initialFirstResponder = self.playButton;

		self.player = [AVPlayer playerWithURL:url];
		self.player.actionAtItemEnd = AVPlayerActionAtItemEndPause;
		NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
		[center addObserver:self selector:@selector(playbackDidEnd:) name:AVPlayerItemDidPlayToEndTimeNotification object:self.player.currentItem];
		[center addObserver:self selector:@selector(playbackDidFail:) name:AVPlayerItemFailedToPlayToEndTimeNotification object:self.player.currentItem];
		[self updatePlaybackControls];
	}

	return self;
}

- (void) setupControlsInView:(NSView *)view
{
	NSImageSymbolConfiguration* symbol_config = [NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightSemibold];
	self.playImage = [[NSImage imageWithSystemSymbolName:@"play.fill" accessibilityDescription:@"Play"] imageWithSymbolConfiguration:symbol_config];
	self.pauseImage = [[NSImage imageWithSystemSymbolName:@"pause.fill" accessibilityDescription:@"Pause"] imageWithSymbolConfiguration:symbol_config];

	self.playButton = [NSButton buttonWithTitle:@"" target:self action:@selector(togglePlayback:)];
	self.playButton.bordered = NO;
	self.playButton.imagePosition = NSImageOnly;
	self.playButton.keyEquivalent = @" ";
	self.playButton.keyEquivalentModifierMask = 0;

	self.positionSlider = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(changePosition:)];
	self.positionSlider.continuous = NO;
	[self.positionSlider setAccessibilityLabel:@"Playback position"];

	self.elapsedField = [NSTextField labelWithString:@"0:00"];
	self.durationField = [NSTextField labelWithString:@"—"];
	self.statusField = [NSTextField labelWithString:@""];
	self.statusField.alignment = NSTextAlignmentCenter;
	self.statusField.lineBreakMode = NSLineBreakByTruncatingTail;
	for (NSTextField* field in @[ self.elapsedField, self.durationField, self.statusField ]) {
		field.font = [NSFont monospacedDigitSystemFontOfSize:[NSFont smallSystemFontSize] weight:NSFontWeightRegular];
		field.textColor = NSColor.secondaryLabelColor;
	}

	NSButton* play = self.playButton;
	NSSlider* position = self.positionSlider;
	NSTextField* elapsed = self.elapsedField;
	NSTextField* duration = self.durationField;
	NSTextField* status = self.statusField;
	for (NSView* control in @[ play, position, elapsed, duration, status ]) {
		control.translatesAutoresizingMaskIntoConstraints = NO;
		[view addSubview:control];
	}

	[NSLayoutConstraint activateConstraints:@[
		[play.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:16],
		[play.centerYAnchor constraintEqualToAnchor:position.centerYAnchor],
		[play.widthAnchor constraintEqualToConstant:32],
		[play.heightAnchor constraintEqualToConstant:28],
		[position.leadingAnchor constraintEqualToAnchor:play.trailingAnchor constant:12],
		[position.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-16],
		[position.topAnchor constraintEqualToAnchor:view.topAnchor constant:20],
		[elapsed.leadingAnchor constraintEqualToAnchor:position.leadingAnchor],
		[elapsed.topAnchor constraintEqualToAnchor:position.bottomAnchor constant:8],
		[duration.trailingAnchor constraintEqualToAnchor:position.trailingAnchor],
		[duration.firstBaselineAnchor constraintEqualToAnchor:elapsed.firstBaselineAnchor],
		[status.centerXAnchor constraintEqualToAnchor:position.centerXAnchor],
		[status.firstBaselineAnchor constraintEqualToAnchor:elapsed.firstBaselineAnchor],
		[status.leadingAnchor constraintGreaterThanOrEqualToAnchor:elapsed.trailingAnchor constant:8],
		[status.trailingAnchor constraintLessThanOrEqualToAnchor:duration.leadingAnchor constant:-8]
	]];
}

- (void) showWindow:(id)sender
{
	[super showWindow:sender];

	if (self.playbackTimer == nil && self.player != nil) {
		__weak MBAudioPreviewController* weak_self = self;
		self.playbackTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 / 30.0 repeats:YES block:^(NSTimer* timer) {
			[weak_self updatePlaybackControls];
		}];

		[self.player play];
		[self updatePlaybackControls];
	}
}

- (void) updatePlaybackControls
{
	AVPlayerItem* item = self.player.currentItem;
	if (self.player.status == AVPlayerStatusFailed || item.status == AVPlayerItemStatusFailed) {
		[self showPlaybackError];
		return;
	}

	BOOL is_playing = (self.player.timeControlStatus != AVPlayerTimeControlStatusPaused);
	[self updatePlayButtonForPlaying:is_playing];

	Float64 elapsed = CMTimeGetSeconds(self.player.currentTime);
	Float64 duration = CMTimeGetSeconds(item.duration);
	BOOL can_seek = isfinite(duration) && duration > 0;
	if (self.didReachEnd && can_seek) {
		elapsed = duration;
	}
	NSString* elapsed_text = MBAudioTimeString(isfinite(elapsed) ? elapsed : 0);
	NSString* duration_text = MBAudioTimeString(duration);
	if (![self.elapsedField.stringValue isEqualToString:elapsed_text]) {
		self.elapsedField.stringValue = elapsed_text;
	}
	if (![self.durationField.stringValue isEqualToString:duration_text]) {
		self.durationField.stringValue = duration_text;
	}
	if (self.positionSlider.enabled != can_seek) {
		self.positionSlider.enabled = can_seek;
	}
	double position = can_seek && isfinite(elapsed) ? MIN(1.0, MAX(0.0, elapsed / duration)) : 0;
	if (self.positionSlider.doubleValue != position) {
		self.positionSlider.doubleValue = position;
	}

	NSString* status = @"";
	if (item.status == AVPlayerItemStatusUnknown) {
		status = @"Loading audio…";
	}
	else if (self.player.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate) {
		status = @""; // Buffering...
	}
	if (![self.statusField.stringValue isEqualToString:status]) {
		self.statusField.stringValue = status;
	}
}

- (void) updatePlayButtonForPlaying:(BOOL)isPlaying
{
	NSImage* image = isPlaying ? self.pauseImage : self.playImage;
	if (self.playButton.image != image) {
		NSString* label = isPlaying ? @"Pause" : @"Play";
		self.playButton.image = image;
		self.playButton.toolTip = label;
		[self.playButton setAccessibilityLabel:label];
	}
}

- (void) togglePlayback:(NSButton *)sender
{
	if (self.player.timeControlStatus == AVPlayerTimeControlStatusPaused) {
		if (self.didReachEnd) {
			self.didReachEnd = NO;
			[self.player seekToTime:kCMTimeZero];
		}
		[self.player play];
	}
	else {
		[self.player pause];
	}

	[self updatePlaybackControls];
}

- (void) changePosition:(NSSlider *)sender
{
	Float64 duration = CMTimeGetSeconds(self.player.currentItem.duration);
	if (isfinite(duration) && duration > 0) {
		self.didReachEnd = (sender.doubleValue >= 1.0);
		[self.player seekToTime:CMTimeMakeWithSeconds(duration * sender.doubleValue, 600) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
	}
}

- (void) playbackDidEnd:(NSNotification *)notification
{
	dispatch_async(dispatch_get_main_queue(), ^{
		if (notification.object == self.player.currentItem) {
			self.didReachEnd = YES;
			[self updatePlaybackControls];
		}
	});
}

- (void) playbackDidFail:(NSNotification *)notification
{
	dispatch_async(dispatch_get_main_queue(), ^{
		if (notification.object == self.player.currentItem) {
			[self showPlaybackError];
		}
	});
}

- (void) showPlaybackError
{
	[self stopPlayback];
	[self updatePlayButtonForPlaying:NO];
	self.playButton.enabled = NO;
	self.positionSlider.enabled = NO;
	self.statusField.stringValue = @"Could not play this audio file.";
}

- (void) stopPlayback
{
	[self.playbackTimer invalidate];
	self.playbackTimer = nil;
	[self.player pause];
	[self.player replaceCurrentItemWithPlayerItem:nil];
	self.player = nil;
}

- (void) windowWillClose:(NSNotification *)notification
{
	[self stopPlayback];
	[[NSNotificationCenter defaultCenter] postNotificationName:kPhotoWindowDidCloseNotification object:self];
}

@end
