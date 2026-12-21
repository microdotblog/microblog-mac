//
//  RFAllPostsController.m
//  Snippets
//
//  Created by Manton Reece on 3/23/19.
//  Copyright © 2019 Riverfold Software. All rights reserved.
//

#import "RFAllPostsController.h"

#import "RFPostCell.h"
#import "RFPost.h"
#import "RFBlogsController.h"
#import "RFClient.h"
#import "RFSettings.h"
#import "RFConstants.h"
#import "RFMacros.h"
#import "MBMenus.h"
#import "MBNote.h"
#import "MBNotesFolder.h"
#import "SAMKeychain+Helper.h"
#import "UUDate.h"
#import "NSString+Extras.h"
#import "NSAlert+Extras.h"
#import "NSError+Extras.h"

static NSInteger const kRecentPostsInitialLimit = 15;
static NSInteger const kRecentPostsBackgroundLimit = 100;
static NSInteger const kAllPostsSegmentTag = 0;
static NSInteger const kDraftsSegmentTag = 1;
static NSInteger const kScheduledSegmentTag = 2;
static CGFloat const kAllPostsSegmentWidth = 76.0;
static CGFloat const kDraftsSegmentWidth = 68.0;
static CGFloat const kScheduledSegmentWidth = 90.0;
static NSString* const kSegmentStateCacheKey = @"PostsSegmentStateByHostname";
static NSInteger const kSegmentStateDrafts = 1 << 0;
static NSInteger const kSegmentStateScheduled = 1 << 1;
static NSString* const kPostConversionDidFinishNotification = @"MBPostConversionDidFinishNotification";
// The Posts controller is replaced when switching sidebar panes.
static BOOL sConvertingPostToNote = NO;

static NSString* RFPostResponseError(UUHttpResponse* response)
{
	NSDictionary* result = [response.parsedResponse isKindOfClass:[NSDictionary class]] ? response.parsedResponse : nil;
	if (result[@"error"]) {
		id description = result[@"error_description"];
		if ([description isKindOfClass:[NSString class]] && [description length] > 0) {
			return description;
		}
		id error = result[@"error"];
		if ([error isKindOfClass:[NSString class]] && [error length] > 0) {
			return error;
		}
	}

	NSInteger status = response.httpResponse.statusCode;
	BOOL http_success = (status >= 200 && status < 300);
	if (response.httpError || !http_success || result[@"error"]) {
		return [response.httpError mb_networkMessageWithResponse:http_success ? nil : response.httpResponse] ?: @"Micro.blog returned an unexpected response.";
	}
	return nil;
}

static id RFPostSourceValue(NSDictionary* properties, NSString* key)
{
	id values = properties[key];
	return [values isKindOfClass:[NSArray class]] ? [values firstObject] : nil;
}

static NSString* RFPostNoteText(id source, NSNumber* postID)
{
	id properties = [source isKindOfClass:[NSDictionary class]] ? source[@"properties"] : nil;
	if (![properties isKindOfClass:[NSDictionary class]] || ![postID isEqual:RFPostSourceValue(properties, @"uid")]) {
		return nil;
	}
	if (![@"draft" isEqual:RFPostSourceValue(properties, @"post-status")]) {
		return nil;
	}

	id names = properties[@"name"];
	if (names && ![names isKindOfClass:[NSArray class]]) {
		return nil;
	}
	id body = RFPostSourceValue(properties, @"content");
	id title = RFPostSourceValue(properties, @"name");
	if (![body isKindOfClass:[NSString class]] || (title && title != [NSNull null] && ![title isKindOfClass:[NSString class]])) {
		return nil;
	}
	if ([title isKindOfClass:[NSString class]] && [title length] > 0) {
		NSString* heading = [[title componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
		return [NSString stringWithFormat:@"# %@\n\n%@", heading, body];
	}
	return body;
}

static NSString* RFPostNoteKey(void)
{
	return [MBNote cleanKey:[SAMKeychain mb_passwordForService:@"Micro.blog Notes" account:@""]];
}

@interface RFAllPostsController () <NSMenuDelegate>

@property (strong, nonatomic) IBOutlet NSMenuItem* postActionsSeparator;
@property (assign, nonatomic) BOOL isObservingWindowNotifications;
@property (assign, nonatomic) NSInteger postsRequestID;
@property (assign, nonatomic) BOOL isShowingScheduled;
@property (assign, nonatomic) BOOL hasLoadedPosts;
@property (assign, nonatomic) BOOL hasLoadedDrafts;
@property (assign, nonatomic) BOOL hasCachedSegmentState;
@property (assign, nonatomic) BOOL isFindingConversation;
@property (assign, nonatomic) BOOL isSearching;
@property (strong, nonatomic) NSArray* scheduledPosts;
@property (strong, nonatomic) NSTimer* scheduledPostsTimer;

@end

@implementation RFAllPostsController

- (id) initShowingPages:(BOOL)isShowingPages
{
	self = [super initWithNibName:@"AllPosts" bundle:nil];
	if (self) {
		self.isShowingPages = isShowingPages;
	}
	
	return self;
}

- (void) viewDidLoad
{
	[super viewDidLoad];
	
	[self setupTable];
	[self setupBlogName];
	[self setupNotifications];
	[self setupBrowser];
	[self setupTabs];
	
	[self fetchPosts];
	[self fetchDrafts];
}

- (void) viewDidAppear
{
	[super viewDidAppear];

	if (!self.isObservingWindowNotifications && self.view.window != nil) {
		self.isObservingWindowNotifications = YES;
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(windowDidBecomeKeyNotification:) name:NSWindowDidBecomeKeyNotification object:self.view.window];
	}

	BOOL was_showing_scheduled = self.isShowingScheduled;
	[self updateScheduledPosts];
	if (was_showing_scheduled) {
		if (self.isShowingScheduled) {
			self.currentPosts = self.scheduledPosts;
		}
		else {
			self.currentPosts = self.allPosts;
		}
	}
	[self.tableView reloadData];
	[self refreshDestinationsCache];
}

- (void) dealloc
{
	[self.scheduledPostsTimer invalidate];

	if (self.isObservingWindowNotifications) {
		[[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidBecomeKeyNotification object:nil];
	}
}

- (void) viewDidDisappear
{
	[super viewDidDisappear];
	[self.scheduledPostsTimer invalidate];
	self.scheduledPostsTimer = nil;

	if (self.isObservingWindowNotifications) {
		self.isObservingWindowNotifications = NO;
		[[NSNotificationCenter defaultCenter] removeObserver:self name:NSWindowDidBecomeKeyNotification object:nil];
	}
}

- (void) setupTable
{
	[self.tableView registerNib:[[NSNib alloc] initWithNibNamed:@"PostCell" bundle:nil] forIdentifier:@"PostCell"];
	[self.tableView setTarget:self];
	[self.tableView setDoubleAction:@selector(openRow:)];
	self.tableView.menu.delegate = self;
	self.tableView.alphaValue = 0.0;
}

- (void) setupBlogName
{
	NSString* s = [RFSettings stringForKey:kCurrentDestinationName];
	if (s) {
		self.blogNameButton.title = s;
	}
	else {
		self.blogNameButton.title = [RFSettings stringForKey:kAccountDefaultSite];
	}
	self.blogNameButton.toolTip = self.blogNameButton.title;

	if ([self.blogNameButton isKindOfClass:[RFHostnameButton class]]) {
		((RFHostnameButton*) self.blogNameButton).showsChevron = [RFBlogsController hasMultipleCachedDestinations];
	}
}

- (void) setupNotifications
{
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(updatedBlogNotification:) name:kUpdatedBlogNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(closePostingNotification:) name:kClosePostingNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(draftDidUpdateNotification:) name:kDraftDidUpdateNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(autosavedDraftDidCreateNotification:) name:kAutosavedDraftDidCreateNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(autosavedDraftDidUpdateNotification:) name:kAutosavedDraftDidUpdateNotification object:nil];
	[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(postConversionDidFinishNotification:) name:kPostConversionDidFinishNotification object:nil];
}

- (void) setupTabs
{
	[self.segmentedControl setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	[self loadCachedSegmentState];
}

- (void) updateSegmentedControlVisibility
{
	BOOL has_refreshed_segment_state = self.hasLoadedPosts || self.hasLoadedDrafts;
	BOOL has_segment_state = self.hasCachedSegmentState || has_refreshed_segment_state;
	self.segmentedControl.hidden = self.isShowingPages || !has_segment_state || (self.segmentedControl.segmentCount < 2);
}

- (void) disableTabs
{
	self.segmentedControl.enabled = NO;
	[self.segmentedControl setSelectedSegment:0];
	self.isShowingDrafts = NO;
	self.isShowingScheduled = NO;
}

- (void) updateSegments
{
	if (self.isShowingPages) {
		return;
	}

	BOOL has_drafts = self.hasLoadedDrafts ? (self.draftPosts.count > 0) : [self hasSegmentWithTag:kDraftsSegmentTag];
	BOOL has_scheduled_posts = self.hasLoadedPosts ? (self.scheduledPosts.count > 0) : [self hasSegmentWithTag:kScheduledSegmentTag];
	[self applySegmentsShowingDrafts:has_drafts scheduled:has_scheduled_posts];
	[self cacheSegmentStateShowingDrafts:has_drafts scheduled:has_scheduled_posts];
	[self updateSegmentedControlVisibility];
}

- (BOOL) hasSegmentWithTag:(NSInteger)tag
{
	for (NSInteger i = 0; i < self.segmentedControl.segmentCount; i++) {
		if ([self.segmentedControl tagForSegment:i] == tag) {
			return YES;
		}
	}

	return NO;
}

- (void) applySegmentsShowingDrafts:(BOOL)hasDrafts scheduled:(BOOL)hasScheduled
{
	NSInteger selected_tag = kAllPostsSegmentTag;
	if (self.isShowingDrafts) {
		selected_tag = kDraftsSegmentTag;
	}
	else if (self.isShowingScheduled) {
		selected_tag = kScheduledSegmentTag;
	}

	NSInteger segment_count = 1;
	if (hasDrafts) {
		segment_count++;
	}
	if (hasScheduled) {
		segment_count++;
	}
	self.segmentedControl.segmentCount = segment_count;

	NSInteger segment_index = 0;
	NSInteger selected_index = 0;
	[self.segmentedControl setLabel:@"All Posts" forSegment:segment_index];
	[self.segmentedControl setTag:kAllPostsSegmentTag forSegment:segment_index];
	[self.segmentedControl setWidth:kAllPostsSegmentWidth forSegment:segment_index];

	if (hasDrafts) {
		segment_index++;
		[self.segmentedControl setLabel:@"Drafts" forSegment:segment_index];
		[self.segmentedControl setTag:kDraftsSegmentTag forSegment:segment_index];
		[self.segmentedControl setWidth:kDraftsSegmentWidth forSegment:segment_index];
		if (selected_tag == kDraftsSegmentTag) {
			selected_index = segment_index;
		}
	}
	else if (selected_tag == kDraftsSegmentTag) {
		self.isShowingDrafts = NO;
	}

	if (hasScheduled) {
		segment_index++;
		[self.segmentedControl setLabel:@"Scheduled" forSegment:segment_index];
		[self.segmentedControl setTag:kScheduledSegmentTag forSegment:segment_index];
		[self.segmentedControl setWidth:kScheduledSegmentWidth forSegment:segment_index];
		if (selected_tag == kScheduledSegmentTag) {
			selected_index = segment_index;
		}
	}
	else if (selected_tag == kScheduledSegmentTag) {
		self.isShowingScheduled = NO;
	}

	[self.segmentedControl setSelectedSegment:selected_index];
}

- (NSString *) currentBlogHostname
{
	NSString* hostname = [RFSettings stringForKey:kCurrentDestinationName];
	if (hostname.length == 0) {
		hostname = [RFSettings stringForKey:kAccountDefaultSite];
	}

	return hostname.lowercaseString ?: @"";
}

- (void) loadCachedSegmentState
{
	self.hasCachedSegmentState = NO;
	if (self.isShowingPages) {
		[self applySegmentsShowingDrafts:NO scheduled:NO];
		[self updateSegmentedControlVisibility];
		return;
	}

	NSString* hostname = [self currentBlogHostname];
	NSDictionary* cached_states = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kSegmentStateCacheKey];
	NSNumber* state_number = [cached_states objectForKey:hostname];
	if (hostname.length > 0 && [state_number isKindOfClass:[NSNumber class]]) {
		NSInteger state = state_number.integerValue;
		BOOL has_drafts = ((state & kSegmentStateDrafts) != 0);
		BOOL has_scheduled_posts = ((state & kSegmentStateScheduled) != 0);
		self.hasCachedSegmentState = YES;
		[self applySegmentsShowingDrafts:has_drafts scheduled:has_scheduled_posts];
	}
	else {
		[self applySegmentsShowingDrafts:NO scheduled:NO];
	}

	[self updateSegmentedControlVisibility];
}

- (void) cacheSegmentStateShowingDrafts:(BOOL)hasDrafts scheduled:(BOOL)hasScheduled
{
	NSString* hostname = [self currentBlogHostname];
	if (hostname.length == 0) {
		return;
	}

	NSInteger state = 0;
	if (hasDrafts) {
		state |= kSegmentStateDrafts;
	}
	if (hasScheduled) {
		state |= kSegmentStateScheduled;
	}

	NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
	NSMutableDictionary* cached_states = [[defaults dictionaryForKey:kSegmentStateCacheKey] mutableCopy];
	if (cached_states == nil) {
		cached_states = [NSMutableDictionary dictionary];
	}
	[cached_states setObject:@(state) forKey:hostname];
	[defaults setObject:cached_states forKey:kSegmentStateCacheKey];
	self.hasCachedSegmentState = YES;
}

- (void) updateScheduledPosts
{
	NSDate* now = [NSDate date];
	NSMutableArray* scheduled_posts = [NSMutableArray array];
	NSDate* next_post_date = nil;
	for (RFPost* post in self.allPosts) {
		if ((post.postedAt != nil) && ([post.postedAt compare:now] == NSOrderedDescending)) {
			[scheduled_posts addObject:post];
			if ((next_post_date == nil) || ([post.postedAt compare:next_post_date] == NSOrderedAscending)) {
				next_post_date = post.postedAt;
			}
		}
	}

	self.scheduledPosts = scheduled_posts;
	[self updateSegments];
	[self scheduleScheduledPostsUpdateForDate:next_post_date];
}

- (void) scheduleScheduledPostsUpdateForDate:(NSDate *)date
{
	[self.scheduledPostsTimer invalidate];
	self.scheduledPostsTimer = nil;

	if ((date == nil) || (self.view.window == nil)) {
		return;
	}

	NSTimeInterval interval = MAX([date timeIntervalSinceNow] + 0.1, 0.1);
	self.scheduledPostsTimer = [NSTimer timerWithTimeInterval:interval target:self selector:@selector(scheduledPostsTimerFired:) userInfo:nil repeats:NO];
	[[NSRunLoop mainRunLoop] addTimer:self.scheduledPostsTimer forMode:NSRunLoopCommonModes];
}

- (void) scheduledPostsTimerFired:(NSTimer *)timer
{
	self.scheduledPostsTimer = nil;
	BOOL was_showing_scheduled = self.isShowingScheduled;
	[self updateScheduledPosts];

	if (was_showing_scheduled) {
		if (self.isShowingScheduled) {
			self.currentPosts = self.scheduledPosts;
		}
		else {
			self.currentPosts = self.allPosts;
		}
	}

	[self.tableView reloadData];
}

- (void) setupBrowser
{
	self.browserMenuItem.title = [NSString mb_openInBrowserString];
}

- (void) refreshPosts
{
	if (self.isShowingDrafts) {
		[self fetchDrafts];
	}
	else {
		[self fetchPosts];
	}
}

- (void) fetchPosts
{
	if (self.searchField.stringValue.length >= 4) {
		[self search:self.searchField];
		return;
	}

	self.hasLoadedPosts = NO;
	[self updateSegmentedControlVisibility];
	[self fetchPostsForSearch:@""];
}

- (void) fetchPostsForSearch:(NSString *)search
{
	self.postsRequestID++;
	NSInteger request_id = self.postsRequestID;

	if (search.length == 0) {
		[self fetchPostsForSearch:search limit:kRecentPostsInitialLimit offset:0 existingPosts:nil requestID:request_id fetchMore:YES];
	}
	else {
		[self fetchPostsForSearch:search limit:0 offset:0 existingPosts:nil requestID:request_id fetchMore:NO];
	}
}

- (void) fetchPostsForSearch:(NSString *)search limit:(NSInteger)limit offset:(NSInteger)offset existingPosts:(NSArray *)existingPosts requestID:(NSInteger)requestID fetchMore:(BOOL)fetchMore
{
	NSString* destination_uid = [RFSettings stringForKey:kCurrentDestinationUID];
	if (destination_uid == nil) {
		destination_uid = @"";
	}

	NSMutableDictionary* args;
	NSString* channel;
	
	if (self.isShowingPages) {
		channel = @"pages";
	}
	else {
		channel = @"default";
	}
	
	args = [@{
		@"q": @"source",
		@"mp-destination": destination_uid,
		@"mp-channel": channel,
		@"filter": search
	} mutableCopy];
	
	if (limit > 0) {
		[args setObject:@(limit) forKey:@"limit"];
		[args setObject:@(offset) forKey:@"offset"];
	}

	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		if (response.httpError || ![response.parsedResponse isKindOfClass:[NSDictionary class]] || ![response.parsedResponse[@"items"] isKindOfClass:[NSArray class]]) {
			RFDispatchMainAsync(^{
				NSString* current_search = self.searchField.stringValue ?: @"";
				BOOL is_local_search = (search.length == 0 && current_search.length < 4);
				if ((requestID == self.postsRequestID) && ([current_search isEqualToString:search] || is_local_search)) {
					self.isSearching = NO;
					[self updateLoadingSidebarRow];
					[self.progressSpinner stopAnimation:nil];
					self.blogNameButton.hidden = NO;
					self.tableView.animator.alphaValue = 1.0;
				}
			});
			return;
		}

		if ([response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			NSMutableArray* new_posts = [NSMutableArray array];

			NSArray* items = [response.parsedResponse objectForKey:@"items"];
			for (NSDictionary* item in items) {
				NSDictionary* props = [item objectForKey:@"properties"];
				RFPost* post = [[RFPost alloc] initFromProperties:props];
				post.channel = channel;
				[new_posts addObject:post];
			}
			
			RFDispatchMainAsync (^{
				if (requestID != self.postsRequestID) {
					return;
				}

				NSArray* posts_to_show = new_posts;
				NSString* selected_url = nil;
				NSInteger selected_row = self.tableView.selectedRow;
				if ((selected_row >= 0) && (selected_row < self.currentPosts.count)) {
					RFPost* selected_post = [self.currentPosts objectAtIndex:selected_row];
					selected_url = selected_post.url;
				}

				if (existingPosts.count > 0) {
					NSMutableArray* merged_posts = [existingPosts mutableCopy];
					[merged_posts addObjectsFromArray:new_posts];
					posts_to_show = merged_posts;
				}

				BOOL will_fetch_more = fetchMore && (new_posts.count == limit);
				BOOL was_showing_scheduled = self.isShowingScheduled;
				if (search.length == 0) {
					self.allPosts = posts_to_show;
					self.hasLoadedPosts = YES;
					[self updateScheduledPosts];
					[self updateSegmentedControlVisibility];
				}

				NSString* current_search = self.searchField.stringValue ?: @"";
				BOOL is_local_search = (search.length == 0 && current_search.length > 0 && current_search.length < 4);
				if (self.isShowingDrafts || (![current_search isEqualToString:search] && !is_local_search)) {
					return;
				}

				BOOL is_appending_posts = (existingPosts.count > 0);
				NSInteger existing_count = self.currentPosts.count;
				if (is_local_search) {
					self.currentPosts = [self postsMatchingSearch:current_search];
				}
				else if (self.isShowingScheduled) {
					self.currentPosts = self.scheduledPosts;
				}
				else {
					self.currentPosts = posts_to_show;
				}

				if (is_local_search || self.isShowingScheduled || (was_showing_scheduled && !self.isShowingScheduled)) {
					[self.tableView reloadData];
				}
				else if (is_appending_posts && new_posts.count > 0) {
					NSRange range = NSMakeRange(existing_count, new_posts.count);
					NSIndexSet* row_indexes = [NSIndexSet indexSetWithIndexesInRange:range];
					[self.tableView insertRowsAtIndexes:row_indexes withAnimation:NSTableViewAnimationEffectNone];
				}
				else if (!is_appending_posts) {
					[self.tableView reloadData];
				}
				[self restoreSelectionForPostURL:selected_url];

				[self setupBlogName];
				self.isSearching = NO;
				[self updateLoadingSidebarRow];

				[self.progressSpinner stopAnimation:nil];
				self.blogNameButton.hidden = NO;
				self.tableView.animator.alphaValue = 1.0;

				if (will_fetch_more) {
					NSInteger next_offset = offset + limit;
					BOOL should_fetch_more = (offset == 0);
					[self fetchPostsForSearch:search limit:kRecentPostsBackgroundLimit offset:next_offset existingPosts:posts_to_show requestID:requestID fetchMore:should_fetch_more];
				}
			});
		}
	}];
}

- (void) restoreSelectionForPostURL:(NSString *)url
{
	if (url.length == 0) {
		return;
	}

	for (NSInteger i = 0; i < self.currentPosts.count; i++) {
		RFPost* post = [self.currentPosts objectAtIndex:i];
		if ([post.url isEqualToString:url]) {
			NSIndexSet* index_set = [NSIndexSet indexSetWithIndex:i];
			[self.tableView selectRowIndexes:index_set byExtendingSelection:NO];
			break;
		}
	}
}

- (void) fetchDrafts
{
	self.isDownloadingDrafts = YES;
	self.hasLoadedDrafts = NO;
	[self updateSegmentedControlVisibility];
	
	NSString* destination_uid = [RFSettings stringForKey:kCurrentDestinationUID];
	if (destination_uid == nil) {
		destination_uid = @"";
	}

	NSString* channel = @"default";

	NSDictionary* args = @{
		@"q": @"source",
		@"mp-destination": destination_uid,
		@"mp-channel": channel,
		@"post-status": @"draft"
	};

	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		if ([response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			NSMutableArray* new_posts = [NSMutableArray array];

			NSArray* items = [response.parsedResponse objectForKey:@"items"];
			for (NSDictionary* item in items) {
				NSDictionary* props = [item objectForKey:@"properties"];
				RFPost* post = [[RFPost alloc] initFromProperties:props];
				post.channel = channel;
				[new_posts addObject:post];
			}
			
			RFDispatchMainAsync (^{
				BOOL was_showing_drafts = self.isShowingDrafts;
				self.draftPosts = new_posts;
				self.isDownloadingDrafts = NO;
				self.hasLoadedDrafts = YES;
				[self updateSegments];
				[self updateSegmentedControlVisibility];
				if (was_showing_drafts) {
					if (self.isShowingDrafts) {
						self.currentPosts = self.draftPosts;
					}
					else {
						self.currentPosts = self.allPosts;
					}
					[self.tableView reloadData];
				}
			});
		}
	}];
}

- (void) fetchDraftsQuietlyForPostID:(NSNumber *)postID
{
	if (postID.integerValue <= 0) {
		return;
	}

	NSString* destination_uid = [RFSettings stringForKey:kCurrentDestinationUID];
	if (destination_uid == nil) {
		destination_uid = @"";
	}

	NSString* channel = @"default";
	NSDictionary* args = @{
		@"q": @"source",
		@"mp-destination": destination_uid,
		@"mp-channel": channel,
		@"post-status": @"draft"
	};

	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		if (![response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			return;
		}

		NSMutableArray* new_posts = [NSMutableArray array];
		NSArray* items = [response.parsedResponse objectForKey:@"items"];
		for (NSDictionary* item in items) {
			NSDictionary* props = [item objectForKey:@"properties"];
			RFPost* post = [[RFPost alloc] initFromProperties:props];
			post.channel = channel;
			[new_posts addObject:post];
		}

		RFDispatchMainAsync(^{
			NSString* current_destination_uid = [RFSettings stringForKey:kCurrentDestinationUID] ?: @"";
			if (![current_destination_uid isEqualToString:destination_uid]) {
				return;
			}

			RFPost* updated_post = nil;
			for (RFPost* post in new_posts) {
				if (post.postID.integerValue == postID.integerValue) {
					updated_post = post;
					break;
				}
			}

			self.draftPosts = new_posts;
			self.hasLoadedDrafts = YES;

			if (!self.isShowingDrafts || (updated_post == nil)) {
				return;
			}

			NSInteger row = NSNotFound;
			for (NSInteger i = 0; i < self.currentPosts.count; i++) {
				RFPost* post = [self.currentPosts objectAtIndex:i];
				if (post.postID.integerValue == postID.integerValue) {
					row = i;
					break;
				}
			}

			if ((row != NSNotFound) && (row < self.tableView.numberOfRows)) {
				NSMutableArray* current_posts = [self.currentPosts mutableCopy];
				[current_posts replaceObjectAtIndex:row withObject:updated_post];
				self.currentPosts = current_posts;

				RFPostCell* cell = (RFPostCell*) [self.tableView rowViewAtRow:row makeIfNecessary:YES];
				if ([cell isKindOfClass:[RFPostCell class]]) {
					NSString* search = self.searchField.stringValue ?: @"";
					[cell setupWithPost:updated_post skipPhotos:NO search:search];
					[cell layoutSubtreeIfNeeded];
					[cell setNeedsDisplay:YES];
				}
			}
		});
	}];
}

- (void) stopLoadingSidebarRow
{
	NSDictionary* info = self.isShowingPages ? @{} : @{ kTimelineSidebarRowKey: @(kTimelinePostsSidebarRow) };
	[[NSNotificationCenter defaultCenter] postNotificationName:kTimelineDidStopLoading object:self userInfo:info];
}

- (void) startLoadingSidebarRow
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kTimelineDidStartLoading object:self userInfo:@{
		kTimelineSidebarRowKey: @(kTimelinePostsSidebarRow)
	}];
}

- (void) updateLoadingSidebarRow
{
	if (!self.isShowingPages && (self.isFindingConversation || self.isSearching || sConvertingPostToNote)) {
		[self startLoadingSidebarRow];
	}
	else {
		[self stopLoadingSidebarRow];
	}
}

#pragma mark -

- (IBAction) openRow:(id)sender
{
	NSInteger row = [self.tableView clickedRow];
	if (row < 0) {
		row = [self.tableView selectedRow];
	}
		
	if (row >= 0) {
		RFPost* post = [self.currentPosts objectAtIndex:row];
		[self openPost:post];
	}
}

- (IBAction) openInBrowser:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		RFPost* post = [self.currentPosts objectAtIndex:row];
		NSURL* url = [NSURL URLWithString:post.url];
		[[NSWorkspace sharedWorkspace] openURL:url];
	}
}

- (IBAction) copyLink:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		RFPost* post = [self.currentPosts objectAtIndex:row];
		NSPasteboard* pb = [NSPasteboard generalPasteboard];
		[pb clearContents];
		[pb setString:post.url forType:NSPasteboardTypeString];
	}
}

- (IBAction) copyLinkOrHTML:(id)sender
{
	[self copyLink:sender];
}

- (IBAction) showPostStatus:(NSMenuItem *)sender
{
	NSURL* url = sender.representedObject;
	if (url) {
		[[NSWorkspace sharedWorkspace] openURL:url];
	}
}

- (IBAction) showConversation:(id)sender
{
	NSInteger row = self.tableView.clickedRow;
	if (row < 0) {
		row = self.tableView.selectedRow;
	}
	if ((row < 0) || (row >= self.currentPosts.count)) {
		return;
	}

	RFPost* post = [self.currentPosts objectAtIndex:row];
	if (post.url.length == 0) {
		return;
	}

	self.isFindingConversation = YES;
	[self updateLoadingSidebarRow];

	RFClient* client = [[RFClient alloc] initWithPath:@"/conversation.js"];
	NSDictionary* args = @{
		@"url": post.url,
		@"format": @"jsonfeed"
	};
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		NSString* item_id = nil;
		NSString* error_message = nil;

		if (response.httpError) {
			if (response.httpResponse.statusCode == 404) {
				error_message = @"Micro.blog could not find a conversation for this post.";
			}
			else {
				error_message = [response.httpError mb_networkMessageWithResponse:response.httpResponse];
			}
		}
		else if ([response.parsedResponse isKindOfClass:[NSDictionary class]]) {
			id home_url_value = [response.parsedResponse objectForKey:@"home_page_url"];
			NSString* home_url_s = [home_url_value isKindOfClass:[NSString class]] ? home_url_value : nil;
			NSURL* home_url = [NSURL URLWithString:home_url_s];
			NSString* possible_id = home_url.lastPathComponent;
			NSCharacterSet* non_digits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
			BOOL is_microblog_url = [home_url.host.lowercaseString isEqualToString:@"micro.blog"];
			BOOL has_valid_id = (possible_id.length > 0) && ([possible_id rangeOfCharacterFromSet:non_digits].location == NSNotFound) && (possible_id.integerValue > 0);
			if (is_microblog_url && has_valid_id) {
				item_id = possible_id;
			}
			else {
				error_message = @"Micro.blog returned an invalid conversation URL for this post.";
			}
		}
		else {
			error_message = @"Micro.blog returned an unexpected response for this post.";
		}

		RFDispatchMainAsync(^{
			self.isFindingConversation = NO;
			[self updateLoadingSidebarRow];

			if (self.view.window == nil) {
				return;
			}
			else if (item_id.length > 0) {
				[[NSNotificationCenter defaultCenter] postNotificationName:kShowConversationNotification object:self userInfo:@{ kShowConversationPostIDKey: item_id }];
			}
			else {
				[NSAlert rf_showOneButtonAlert:@"Could Not Show Conversation" message:error_message button:@"OK" completionHandler:NULL];
			}
		});
	}];
}

- (void) openPost:(RFPost *)post
{
	[[NSNotificationCenter defaultCenter] postNotificationName:kOpenPostingNotification object:self userInfo:@{ kOpenPostingPostKey: post }];
}

- (void) focusSearch
{
	[self.searchField becomeFirstResponder];
}

- (void) delete:(id)sender
{
	NSInteger row = self.tableView.selectedRow;
	if (row >= 0) {
		RFPost* post = [self.currentPosts objectAtIndex:row];
		NSString* s = post.title;
		if (s.length == 0) {
			s = [post displaySummary];
			if (s.length > 20) {
				s = [s substringToIndex:20];
				s = [s stringByAppendingString:@"..."];
			}
		}
		
		NSAlert* sheet = [[NSAlert alloc] init];
		sheet.messageText = [NSString stringWithFormat:@"Delete \"%@\"?", s];
		sheet.informativeText = @"This post will be removed from your blog and the Micro.blog timeline.";
		[sheet addButtonWithTitle:@"Delete"];
		[sheet addButtonWithTitle:@"Cancel"];
		[sheet beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse returnCode) {
			if (returnCode == 1000) {
				[self deletePost:post];
			}
		}];
	}
}

- (void) deletePost:(RFPost *)post
{
	NSString* destination_uid = [RFSettings stringForKey:kCurrentDestinationUID] ?: @"";

	[self.progressSpinner startAnimation:nil];
	self.blogNameButton.hidden = YES;

	[self deletePostAtURL:post.url destinationUID:destination_uid completion:^(NSString* error) {
		if (error) {
			[self.progressSpinner stopAnimation:nil];
			self.blogNameButton.hidden = NO;
			[NSAlert rf_showOneButtonAlert:@"Error Deleting Post" message:error button:@"OK" completionHandler:NULL];
		}
		else {
			[self fetchPosts];
			[self fetchDrafts];
		}
	}];
}

- (void) deletePostAtURL:(NSString *)url destinationUID:(NSString *)destinationUID completion:(void (^)(NSString *error))completion
{
	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	NSDictionary* args = @{
		@"action": @"delete",
		@"mp-destination": destinationUID,
		@"url": url,
	};

	[client postWithParams:args completion:^(UUHttpResponse* response) {
		RFDispatchMainAsync(^{
			completion(RFPostResponseError(response));
		});
	}];
}

- (RFPost *) draftAtContextMenuRow
{
	NSInteger row = self.tableView.clickedRow;
	if (row < 0) {
		row = self.tableView.selectedRow;
	}
	if (self.isShowingPages || row < 0 || row >= self.currentPosts.count) {
		return nil;
	}

	RFPost* post = self.currentPosts[row];
	return post.isDraft ? post : nil;
}

- (RFPost *) postToConvertToNote
{
	RFPost* post = [self draftAtContextMenuRow];
	if (!post || sConvertingPostToNote || ![post.url isKindOfClass:[NSString class]] || post.url.length == 0 || ![post.postID isKindOfClass:[NSNumber class]] || post.postID.longLongValue <= 0) {
		return nil;
	}
	return [MBNote hasSecretKey] ? post : nil;
}

- (IBAction) convertToNote:(id)sender
{
	RFPost* post = [self postToConvertToNote];
	NSString* username = [RFSettings stringForKey:kAccountUsername];
	if (!post || username.length == 0 || !self.view.window || self.view.window.attachedSheet) {
		return;
	}
	NSString* destination_uid = [RFSettings stringForKey:kCurrentDestinationUID] ?: @"";

	NSAlert* sheet = [[NSAlert alloc] init];
	sheet.messageText = @"Convert to Note?";
	sheet.informativeText = @"The blog post text will be saved as a note to your default notebook and then the original post will be deleted.";
	[sheet addButtonWithTitle:@"Convert"];
	[sheet addButtonWithTitle:@"Cancel"];
	[sheet beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse returnCode) {
		if (returnCode == NSAlertFirstButtonReturn && !sConvertingPostToNote && [username isEqualToString:[RFSettings stringForKey:kAccountUsername]]) {
			[self convertPostToNote:post username:username destinationUID:destination_uid];
		}
	}];
}

- (void) convertPostToNote:(RFPost *)post username:(NSString *)username destinationUID:(NSString *)destinationUID
{
	sConvertingPostToNote = YES;
	[self updateLoadingSidebarRow];

	NSString* url = post.url;
	NSNumber* post_id = post.postID;
	RFClient* client = [[RFClient alloc] initWithPath:@"/micropub"];
	NSDictionary* args = @{ @"q": @"source", @"url": url, @"mp-destination": destinationUID };
	[client getWithQueryArguments:args completion:^(UUHttpResponse* response) {
		dispatch_async(dispatch_get_main_queue(), ^{
			if (![username isEqualToString:[RFSettings stringForKey:kAccountUsername]]) {
				[self finishPostConversionWithError:nil noteSaved:NO];
				return;
			}

			NSString* error = RFPostResponseError(response);
			NSString* text = RFPostNoteText(response.parsedResponse, post_id);
			if (error || text.length == 0) {
				[self finishPostConversionWithError:error ?: @"Micro.blog did not return a draft with text for this post." noteSaved:NO];
				return;
			}
			[self saveNoteWithText:text replacingPostAtURL:url username:username destinationUID:destinationUID];
		});
	}];
}

- (void) saveNoteWithText:(NSString *)text replacingPostAtURL:(NSString *)url username:(NSString *)username destinationUID:(NSString *)destinationUID
{
	NSString* secret_key = RFPostNoteKey();
	NSCharacterSet* non_hex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
	BOOL valid_key = (secret_key.length == 32 || secret_key.length == 48 || secret_key.length == 64) && [secret_key rangeOfCharacterFromSet:non_hex].location == NSNotFound;
	NSString* encrypted_text = valid_key ? [MBNote encryptText:text withKey:secret_key] : nil;
	if (encrypted_text.length == 0) {
		[self finishPostConversionWithError:@"The post could not be encrypted. Check your Notes key." noteSaved:NO];
		return;
	}

	RFClient* client = [[RFClient alloc] initWithPath:@"/notes"];
	NSDictionary* args = @{ @"text": encrypted_text, @"is_encrypted": @YES };
	[client postWithParams:args completion:^(UUHttpResponse* response) {
		dispatch_async(dispatch_get_main_queue(), ^{
			NSString* error = RFPostResponseError(response);
			NSDictionary* result = [response.parsedResponse isKindOfClass:[NSDictionary class]] ? response.parsedResponse : nil;
			id note_id = result[@"id"];
			id metadata = result[@"_microblog"];
			BOOL saved = !error && [note_id isKindOfClass:[NSNumber class]] && [note_id longLongValue] > 0
				&& [encrypted_text isEqual:result[@"content_text"]] && [metadata isKindOfClass:[NSDictionary class]]
				&& [@YES isEqual:metadata[@"is_encrypted"]];
			if (!saved) {
				[self finishPostConversionWithError:error ?: @"Micro.blog could not confirm the encrypted note was saved." noteSaved:NO];
				return;
			}
			if (![username isEqualToString:[RFSettings stringForKey:kAccountUsername]] || ![secret_key isEqualToString:RFPostNoteKey()]) {
				[self finishPostConversionWithError:@"The account or Notes key changed. The original post was kept." noteSaved:YES];
				return;
			}

			[MBNotesFolder saveText:text forNoteID:note_id];
			[[NSNotificationCenter defaultCenter] postNotificationName:kRefreshNotesNotification object:self];
			[self deletePostAtURL:url destinationUID:destinationUID completion:^(NSString* deleteError) {
				NSString* message = deleteError ? [NSString stringWithFormat:@"Micro.blog could not confirm the original post was deleted.\n\n%@", deleteError] : nil;
				[self finishPostConversionWithError:message noteSaved:YES];
				NSString* current_destination = [RFSettings stringForKey:kCurrentDestinationUID] ?: @"";
				if ([username isEqualToString:[RFSettings stringForKey:kAccountUsername]] && [destinationUID isEqualToString:current_destination]) {
					[[NSNotificationCenter defaultCenter] postNotificationName:kPostConversionDidFinishNotification object:self];
				}
			}];
		});
	}];
}

- (void) finishPostConversionWithError:(NSString *)error noteSaved:(BOOL)noteSaved
{
	sConvertingPostToNote = NO;
	[self updateLoadingSidebarRow];

	if (error) {
		NSString* title = noteSaved ? @"Note Saved" : @"Could Not Convert to Note";
		NSString* message = noteSaved ? error : [error stringByAppendingString:@"\n\nThe original post was kept."];
		[NSAlert rf_showOneButtonAlert:title message:message button:@"OK" completionHandler:NULL];
	}
}

- (void) postConversionDidFinishNotification:(NSNotification *)notification
{
	if (!self.isShowingPages && self.view.window) {
		[self fetchPosts];
		[self fetchDrafts];
	}
}

- (IBAction) search:(id)sender
{
	NSString* s = [sender stringValue];
	if (s.length < 4) {
		self.postsRequestID++;
		self.isSearching = NO;
		[self updateLoadingSidebarRow];
		self.tableView.animator.alphaValue = 1.0;
	}

	if (s.length == 0) {
		self.currentPosts = self.allPosts;
		[self.tableView reloadData];
		self.segmentedControl.enabled = YES;
	}
	else if (s.length < 4) {
		// for short queries, just filter local recent posts
		self.currentPosts = [self postsMatchingSearch:s];
	
		[self.tableView reloadData];
		[self disableTabs];
	}
	else {
		self.isSearching = !self.isShowingPages;
		[self updateLoadingSidebarRow];
		[self fetchPostsForSearch:[sender stringValue]];
		[self disableTabs];
	}
}

- (NSArray *) postsMatchingSearch:(NSString *)search
{
	NSString* query = search.lowercaseString;
	NSMutableArray* filtered_posts = [NSMutableArray array];
	for (RFPost* post in self.allPosts) {
		if ([post.title.lowercaseString containsString:query] || [post.text.lowercaseString containsString:query]) {
			[filtered_posts addObject:post];
		}
	}
	return filtered_posts;
}

- (IBAction) blogNameClicked:(id)sender
{
	[self showBlogsMenu];
}

- (void) windowDidBecomeKeyNotification:(NSNotification *)notification
{
	[self refreshDestinationsCache];
}

- (void) refreshDestinationsCache
{
	if ([RFSettings boolForKey:kExternalBlogIsPreferred]) {
		return;
	}

	[RFBlogsController fetchDestinationsInBackgroundWithCompletion:^(NSArray* destinations) {
		#pragma unused(destinations)
		[self setupBlogName];
	}];
}

- (void) showBlogsMenu
{
	if ([RFSettings boolForKey:kExternalBlogIsPreferred]) {
		return;
	}

	NSMenu* menu = [RFBlogsController blogsMenuWithTarget:[RFBlogsController class] action:@selector(selectDestinationMenuItem:)];
	if (menu.numberOfItems == 0) {
		return;
	}

	NSPoint menu_point = NSMakePoint(0.0, NSMinY(self.blogNameButton.bounds));
	[menu popUpMenuPositioningItem:nil atLocation:menu_point inView:self.blogNameButton];
}

- (void) updatedBlogNotification:(NSNotification *)notification
{
	// reset to all posts
	self.isShowingDrafts = NO;
	self.isShowingScheduled = NO;
	self.hasLoadedPosts = NO;
	self.hasLoadedDrafts = NO;
	self.draftPosts = nil;
	self.scheduledPosts = @[];
	[self loadCachedSegmentState];
	
	[self setupBlogName];
	
	[self fetchPosts];
	[self fetchDrafts];
}

- (void) closePostingNotification:(NSNotification *)notification
{
	[self fetchPosts];
	[self fetchDrafts];
}

- (void) draftDidUpdateNotification:(NSNotification *)notification
{
	[self fetchPosts];
	[self fetchDrafts];
}

- (void) autosavedDraftDidCreateNotification:(NSNotification *)notification
{
	if (self.isShowingPages) {
		return;
	}

	[self fetchDrafts];
}

- (void) autosavedDraftDidUpdateNotification:(NSNotification *)notification
{
	if (self.isShowingPages) {
		return;
	}

	NSNumber* post_id = notification.userInfo[kAutosavedDraftPostIDKey];
	[self fetchDraftsQuietlyForPostID:post_id];
}

- (IBAction) segmentChanged:(NSSegmentedControl *)sender
{
	NSInteger selected_tag = [sender tagForSegment:sender.selectedSegment];
	self.isShowingDrafts = (selected_tag == kDraftsSegmentTag);
	self.isShowingScheduled = (selected_tag == kScheduledSegmentTag);
	
	if (self.isShowingDrafts) {
		// if still downloading, wait
		if (self.isDownloadingDrafts) {
			RFDispatchSeconds(2.0, ^{
				if (!self.isShowingDrafts) {
					return;
				}
				
				self.currentPosts = self.draftPosts;
				[self.tableView reloadData];
			});
			return;
		}
		else {
			self.currentPosts = self.draftPosts;
		}
	}
	else if (self.isShowingScheduled) {
		[self updateScheduledPosts];
		if (self.isShowingScheduled) {
			self.currentPosts = self.scheduledPosts;
		}
		else {
			self.currentPosts = self.allPosts;
		}
	}
	else {
		self.currentPosts = self.allPosts;
	}
	
	[self.tableView reloadData];
}

- (RFPost *) publishedPostAtContextMenuRow
{
	NSInteger row = self.tableView.clickedRow;
	if (row < 0) {
		row = self.tableView.selectedRow;
	}
	if (self.isShowingPages || row < 0 || row >= self.currentPosts.count) {
		return nil;
	}

	RFPost* post = self.currentPosts[row];
	if (post.isDraft || !post.postedAt || [post.postedAt timeIntervalSinceNow] > 0 || ![post.url isKindOfClass:[NSString class]] || !post.url.length) {
		return nil;
	}
	return post;
}

- (NSURL *) statusURLForPost:(RFPost *)post
{
	if (![post.postID isKindOfClass:[NSNumber class]] || post.postID.longLongValue <= 0) {
		return nil;
	}

	// The status page accepts the blog hostname in place of its numeric site ID.
	NSString* hostname = [NSURL URLWithString:post.url].host;
	if (!hostname.length) {
		return nil;
	}
	return [NSURL URLWithString:[NSString stringWithFormat:@"https://micro.blog/account/posts/%@/status/%@", hostname, post.postID]];
}

- (void) menuNeedsUpdate:(NSMenu *)menu
{
	RFPost* post = [self publishedPostAtContextMenuRow];
	NSURL* status_url = [self statusURLForPost:post];
	BOOL can_show_conversation = post && !self.isFindingConversation;
	self.postActionsSeparator.hidden = !can_show_conversation && !status_url;

	for (NSMenuItem* item in menu.itemArray) {
		if (item.action == @selector(showConversation:)) {
			item.hidden = !can_show_conversation;
			item.enabled = can_show_conversation;
		}
		else if (item.action == @selector(showPostStatus:)) {
			item.representedObject = status_url;
			item.hidden = (status_url == nil);
		}
		else if (item.action == @selector(convertToNote:)) {
			item.hidden = ([self draftAtContextMenuRow] == nil);
			item.enabled = ([self postToConvertToNote] != nil);
		}
	}
}

- (BOOL) validateMenuItem:(NSMenuItem *)item
{
	if (item.action == @selector(showPostStatus:)) {
		return (item.representedObject != nil);
	}
	else if (item.action == @selector(showConversation:)) {
		return [self publishedPostAtContextMenuRow] && !self.isFindingConversation;
	}
	else if (item.action == @selector(convertToNote:)) {
		return ([self postToConvertToNote] != nil);
	}
	else if (item.action == @selector(copyLinkOrHTML:)) {
		[item setTitle:@"Copy Link"];
		NSInteger row = self.tableView.selectedRow;
		return (row >= 0);
	}
	
	return YES;
}

#pragma mark -

- (NSInteger) numberOfRowsInTableView:(NSTableView *)tableView
{
	return self.currentPosts.count;
}

- (NSTableRowView *) tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row
{
	RFPostCell* cell = [tableView makeViewWithIdentifier:@"PostCell" owner:self];

	if (row < self.currentPosts.count) {
		RFPost* post = [self.currentPosts objectAtIndex:row];
		NSString* q = self.searchField.stringValue;
		[cell setupWithPost:post skipPhotos:NO search:q];
	}
	
	return cell;
}

@end
