//
//  RFPost.m
//  Snippets
//
//  Created by Manton Reece on 3/24/19.
//  Copyright © 2019 Riverfold Software. All rights reserved.
//

#import "RFPost.h"

#import "RFClient.h"
#import "RFMacros.h"
#import "NSError+Extras.h"
#import "NSString+Extras.h"
#import "MMMarkdown.h"
#import "UUDate.h"

@implementation RFPost

- (id) initFromProperties:(NSDictionary *)props
{
	self = [super init];
	if (self) {
		self.postID = [[props objectForKey:@"uid"] firstObject];
		self.title = [[props objectForKey:@"name"] firstObject];
		self.text = [[props objectForKey:@"content"] firstObject];
		self.summary = [[props objectForKey:@"summary"] firstObject];
		self.url = [[props objectForKey:@"url"] firstObject];

		NSString* date_s = [[props objectForKey:@"published"] firstObject];
		self.postedAt = [NSDate uuDateFromRfc3339String:date_s];

		NSString* status = [[props objectForKey:@"post-status"] firstObject];
		self.isDraft = [status isEqualToString:@"draft"];
		
		self.categories = @[];
		if ([[props objectForKey:@"category"] count] > 0) {
			self.categories = [props objectForKey:@"category"];
		}

		self.syndication = @[];
		if ([[props objectForKey:@"syndication"] count] > 0) {
			self.syndication = [props objectForKey:@"syndication"];
		}
	}
	
	return self;
}

- (NSString *) displayHTML
{
	NSString* text = self.text ?: @"";
	return [MMMarkdown HTMLStringWithMarkdown:text error:NULL] ?: text;
}

- (NSString *) displaySummary
{
	return [RFPost displaySummaryForHTML:[self displayHTML]];
}

+ (NSString *) displaySummaryForHTML:(NSString *)html
{
	NSString* s = @"";
	if (html.length > 0) {
		s = [html rf_stripHTML];
		
		// special case to fix shortcodes
		s = [s stringByReplacingOccurrencesOfString:@"{{&lt; " withString:@"{{< "];

		if (s.length > 300) {
			s = [s substringToIndex:300];
			s = [s stringByAppendingString:@"..."];
		}
		
		s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
	}
	
	return s;
}

- (BOOL) isPage
{
	return [self.channel isEqualToString:@"pages"];
}

- (void) fetchTimelineItemIDWithCompletion:(void (^)(NSString* itemID, NSString* errorMessage))handler
{
	RFClient* client = [[RFClient alloc] initWithPath:@"/conversation.js"];
	NSDictionary* args = @{
		@"url": self.url,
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
			NSURL* home_url = home_url_s.length ? [NSURL URLWithString:home_url_s] : nil;
			NSString* possible_id = home_url.lastPathComponent;
			NSCharacterSet* non_digits = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789"] invertedSet];
			BOOL is_microblog_url = [home_url.host.lowercaseString isEqualToString:@"micro.blog"];
			BOOL has_valid_id = (possible_id.length > 0) && (possible_id.length <= 19) &&
				![possible_id hasPrefix:@"0"] && ([possible_id rangeOfCharacterFromSet:non_digits].location == NSNotFound);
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
			handler(item_id, error_message);
		});
	}];
}

@end
