//
//  RFPostCell.m
//  Snippets
//
//  Created by Manton Reece on 3/24/19.
//  Copyright © 2019 Riverfold Software. All rights reserved.
//

#import "RFPostCell.h"

#import "RFPhotoCell.h"
#import "RFPhoto.h"
#import "RFPost.h"
#import "MBDraftLabel.h"
#import "UUHttpSession.h"
#import "HTMLParser.h"
#import "RFMacros.h"
#import "NSAppearance+Extras.h"

// https://github.com/zootreeves/Objective-C-HMTL-Parser (comments say it's MIT)

static NSString* const kPhotoCellIdentifier = @"PhotoCell";

@interface RFPostPhotoScrollView : NSScrollView

@end

@implementation RFPostPhotoScrollView

- (void) scrollWheel:(NSEvent *)event
{
	CGFloat delta_x = fabs (event.scrollingDeltaX);
	CGFloat delta_y = fabs (event.scrollingDeltaY);
	if (delta_y > delta_x) {
		NSTableView* table_view = [self enclosingTableView];
		if (table_view.enclosingScrollView != nil) {
			[table_view.enclosingScrollView scrollWheel:event];
			return;
		}
	}

	[super scrollWheel:event];
}

- (NSTableView *) enclosingTableView
{
	NSView* view = self.superview;
	while (view != nil) {
		if ([view isKindOfClass:[NSTableView class]]) {
			return (NSTableView*) view;
		}

		view = view.superview;
	}

	return nil;
}

@end

@implementation RFPostCell

- (void) setupWithPost:(RFPost *)post
{
	[self setupWithPost:post skipPhotos:NO];
}

- (void) setupWithPost:(RFPost *)post skipPhotos:(BOOL)skipPhotos
{
	[self setupWithPost:post skipPhotos:skipPhotos search:@""];
}

- (void) setupWithPost:(RFPost *)post skipPhotos:(BOOL)skipPhotos search:(NSString *)search
{
	self.post = post;
	self.search = search;

	self.titleField.stringValue = post.title;

	NSString* html = [post displayHTML];
	NSString* summary = [RFPost displaySummaryForHTML:html];
	if (search.length > 0) {
		self.textField.attributedStringValue = [self attributeStringForSummary:summary search:search];
	}
	else if ([summary hasPrefix:@"@"]) {
		self.textField.attributedStringValue = [self attributeStringForReply:summary];
	}
	else {
		self.textField.stringValue = summary;
	}
	
	NSString* date_s = [NSDateFormatter localizedStringFromDate:post.postedAt dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle];
	if (date_s) {
		self.dateField.stringValue = date_s;
	}
	
	BOOL is_scheduled = (post.postedAt != nil) && ([post.postedAt compare:[NSDate date]] == NSOrderedDescending);
	if (post.isDraft) {
		self.draftField.stringValue = @"draft";
		self.draftField.bubbleColor = [[NSColor lightGrayColor] colorWithAlphaComponent:0.5];
		self.draftWidthConstraint.constant = 28;
		self.draftField.hidden = NO;
		self.textRightConstraint.constant = 40;
	}
	else if (is_scheduled) {
		self.draftField.stringValue = @"scheduled";
		self.draftField.bubbleColor = [[NSColor systemGreenColor] colorWithAlphaComponent:0.25];
		self.draftWidthConstraint.constant = 62;
		self.draftField.hidden = NO;
		self.textRightConstraint.constant = 74;
	}
	else {
		self.draftField.hidden = YES;
		self.textRightConstraint.constant = 20;
	}
	
	if (post.title.length == 0) {
		self.textTopConstraint.constant = 10;
	}
	else {
		self.textTopConstraint.constant = 35;
	}
	
	NSMutableArray* new_photos = [NSMutableArray array];
	if (!skipPhotos && html.length > 0) {
		NSError* error = nil;
		// HTMLNode borrows its underlying nodes from the parser.
		__attribute__((objc_precise_lifetime)) HTMLParser* p = [[HTMLParser alloc] initWithString:html error:&error];
		if (error == nil) {
			HTMLNode* body = [p body];
			NSArray* img_tags = [body findChildTags:@"img"];
			for (HTMLNode* img_tag in img_tags) {
				NSString* image_url = [img_tag getAttributeNamed:@"src"];
				if (image_url.length == 0) {
					continue;
				}
				RFPhoto* photo = [[RFPhoto alloc] init];
				photo.publishedURL = image_url;
				[new_photos addObject:photo];
			}

			NSArray* video_tags = [body findChildTags:@"video"];
			for (HTMLNode* video_tag in video_tags) {
				NSString* poster_url = [video_tag getAttributeNamed:@"poster"];
				if ([poster_url length] > 0) {
					RFPhoto* photo = [[RFPhoto alloc] init];
					photo.publishedURL = poster_url;
					[new_photos addObject:photo];
				}
			}
		}
	}
	self.photos = new_photos;
	
	if (self.photos.count == 0) {
		self.dateTopConstraint.constant = 5;
	}
	else {
		self.dateTopConstraint.constant = 90;
	}
	
	[self.photosCollectionView reloadData];
}

- (void) drawBackgroundInRect:(NSRect)dirtyRect
{
	CGRect r = self.bounds;
	[self.backgroundColor set];
	NSRectFill (r);
}

- (void) drawSelectionInRect:(NSRect)dirtyRect
{
	CGRect r = self.bounds;
	if ([self.superview isKindOfClass:[NSTableView class]]) {
		NSTableView* table = (NSTableView *)self.superview;
		if (![table.window isKeyWindow]) {
			self.dateField.textColor = [NSColor colorNamed:@"color_date_text"];
			[[NSColor colorNamed:@"color_row_unfocused_selection"] set];
		}
		else if (table.window.firstResponder == table) {
			self.dateField.textColor = [NSColor colorNamed:@"color_date_text_selected"];
			[[NSColor selectedContentBackgroundColor] set];
		}
		else {
			self.dateField.textColor = [NSColor colorNamed:@"color_date_text"];
			[[NSColor colorNamed:@"color_row_unfocused_selection"] set];
		}
	}
	
	NSRectFill (r);
}

- (void) setSelected:(BOOL)selected
{
	[super setSelected:selected];

	if (selected) {
		self.dateField.textColor = [NSColor colorNamed:@"color_date_text_selected"];
	}
	else {
		self.dateField.textColor = [NSColor colorNamed:@"color_date_text"];
	}
	
	// redo search highlight
	if (self.search.length > 0) {
		self.textField.attributedStringValue = [self attributeStringForSummary:self.textField.stringValue search:self.search];
	}
}

- (NSAttributedString *) attributeStringForSummary:(NSString *)s search:(NSString *)search
{
	NSMutableAttributedString* attr_s = [[NSMutableAttributedString alloc] initWithString:s];

	// make a slightly lighter version of system find highlight color
	NSColor* c = [NSColor findHighlightColor];
	c = [c blendedColorWithFraction:0.8 ofColor:[NSColor whiteColor]];
	
	NSError* error = nil;
	NSRegularExpression* regex = [NSRegularExpression regularExpressionWithPattern:search options:NSRegularExpressionCaseInsensitive error:&error];
	if (regex) {
		[regex enumerateMatchesInString:s options:0 range:NSMakeRange(0, s.length) usingBlock:^(NSTextCheckingResult* result, NSMatchingFlags flags, BOOL* stop) {
			NSRange r = result.range;
			[attr_s addAttribute:NSBackgroundColorAttributeName value:c range:r];
			
			// if selected or dark mode, always use black text
			if (self.selected || [NSAppearance rf_isDarkMode]) {
				[attr_s addAttribute:NSForegroundColorAttributeName value:[NSColor blackColor] range:r];
			}
		}];
	}
	
	return attr_s;
}

- (NSAttributedString *) attributeStringForReply:(NSString *)s
{
	NSMutableAttributedString* attr_s = [[NSMutableAttributedString alloc] initWithString:s];
	
	// look for a leading @username and color it gray
	if (s.length > 0) {
		NSError* error = nil;
		NSRegularExpression* regex = [NSRegularExpression regularExpressionWithPattern:@"^@[A-Za-z0-9_@.]+" options:0 error:&error];
		if (regex && (error == nil)) {
			NSTextCheckingResult* match = [regex firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
			if (match && (match.range.location != NSNotFound) && (match.range.length > 0)) {
				[attr_s addAttribute:NSForegroundColorAttributeName value:[NSColor secondaryLabelColor] range:match.range];
			}
		}
	}
	
	return attr_s;
}

#pragma mark -

- (NSInteger) collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section
{
	return self.photos.count;
}

- (NSCollectionViewItem *) collectionView:(NSCollectionView *)collectionView itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath
{
	RFPhotoCell* item = (RFPhotoCell *)[collectionView makeItemWithIdentifier:kPhotoCellIdentifier forIndexPath:indexPath];
	item.thumbnailImageView.imageScaling = NSImageScaleProportionallyUpOrDown;
	
	if (indexPath.item < self.photos.count) {
		RFPhoto* photo = [self.photos objectAtIndex:indexPath.item];
		item.thumbnailImageView.image = photo.thumbnailImage;
	}
	
	return item;
}

- (void) collectionView:(NSCollectionView *)collectionView willDisplayItem:(NSCollectionViewItem *)item forRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath
{
	if (indexPath.item >= self.photos.count) {
		return;
	}

	RFPhoto* photo = [self.photos objectAtIndex:indexPath.item];
	RFPhotoCell* photo_item = (RFPhotoCell *)item;

	if (photo.thumbnailImage == nil) {
		NSString* url = [NSString stringWithFormat:@"https://cdn.micro.blog/photos/200/%@", photo.publishedURL];

		[UUHttpSession get:url queryArguments:nil completionHandler:^(UUHttpResponse* response) {
			if ([response.parsedResponse isKindOfClass:[NSImage class]]) {
				NSImage* img = response.parsedResponse;
				RFDispatchMain(^{
					photo.thumbnailImage = img;
					NSIndexPath* current_index_path = [collectionView indexPathForItem:photo_item];
					if ([current_index_path isEqual:indexPath] && (indexPath.item < self.photos.count) && ([self.photos objectAtIndex:indexPath.item] == photo)) {
						photo_item.thumbnailImageView.image = img;
					}
				});
			}
		}];
	}
}

- (void) collectionView:(NSCollectionView *)collectionView didSelectItemsAtIndexPaths:(NSSet<NSIndexPath *> *)indexPaths
{
}

@end
