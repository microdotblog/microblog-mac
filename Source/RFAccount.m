//
//  RFAccount.m
//  Snippets
//
//  Created by Manton Reece on 3/22/18.
//  Copyright © 2018 Riverfold Software. All rights reserved.
//

#import "RFAccount.h"

@implementation RFAccount

+ (NSDictionary *) accountInfoFromVerificationResponse:(id)response
{
	if (![response isKindOfClass:[NSDictionary class]]) {
		return nil;
	}
	id username = response[@"username"];
	if (![username isKindOfClass:[NSString class]] || ([username stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0)) {
		return nil;
	}
	id error = response[@"error"];
	if (error && (error != [NSNull null])) {
		return nil;
	}
	NSMutableDictionary* info = [NSMutableDictionary dictionaryWithObject:username forKey:@"username"];
	NSArray* string_keys = @[ @"full_name", @"email", @"gravatar_url", @"default_site", @"token" ];
	NSArray* boolean_keys = @[ @"has_site", @"is_premium", @"is_using_ai", @"is_crossposting_reset" ];
	for (NSString* key in [string_keys arrayByAddingObjectsFromArray:boolean_keys]) {
		id value = response[key];
		// Omitted or null optional fields must not overwrite existing account settings.
		if (!value || (value == [NSNull null])) {
			continue;
		}
		Class expected_class = [string_keys containsObject:key] ? [NSString class] : [NSNumber class];
		if (![value isKindOfClass:expected_class]) {
			return nil;
		}
		info[key] = value;
	}
	return info;
}

+ (NSString *) notesFolder
{
	NSArray* paths = NSSearchPathForDirectoriesInDomains (NSApplicationSupportDirectory, NSUserDomainMask, YES);
	NSString* support_folder = [paths firstObject];

	NSError* error = nil;
	NSString* microblog_folder = [support_folder stringByAppendingPathComponent:@"Micro.blog"];
	[[NSFileManager defaultManager] createDirectoryAtPath:microblog_folder withIntermediateDirectories:YES attributes:nil error:&error];

	NSString* notes_folder = [microblog_folder stringByAppendingPathComponent:@"Notes"];
	[[NSFileManager defaultManager] createDirectoryAtPath:notes_folder withIntermediateDirectories:YES attributes:nil error:&error];

	return notes_folder;
}

+ (NSString *) backupsFolder
{
	NSArray* paths = NSSearchPathForDirectoriesInDomains (NSApplicationSupportDirectory, NSUserDomainMask, YES);
	NSString* support_folder = [paths firstObject];

	NSError* error = nil;
	NSString* microblog_folder = [support_folder stringByAppendingPathComponent:@"Micro.blog"];
	[[NSFileManager defaultManager] createDirectoryAtPath:microblog_folder withIntermediateDirectories:YES attributes:nil error:&error];

	NSString* backups_folder = [microblog_folder stringByAppendingPathComponent:@"Backups"];
	[[NSFileManager defaultManager] createDirectoryAtPath:backups_folder withIntermediateDirectories:YES attributes:nil error:&error];

	return backups_folder;
}

+ (NSString *) logsFolder
{
	NSArray* paths = NSSearchPathForDirectoriesInDomains (NSApplicationSupportDirectory, NSUserDomainMask, YES);
	NSString* support_folder = [paths firstObject];

	NSError* error = nil;
	NSString* microblog_folder = [support_folder stringByAppendingPathComponent:@"Micro.blog"];
	[[NSFileManager defaultManager] createDirectoryAtPath:microblog_folder withIntermediateDirectories:YES attributes:nil error:&error];

	NSString* logs_folder = [microblog_folder stringByAppendingPathComponent:@"Logs"];
	[[NSFileManager defaultManager] createDirectoryAtPath:logs_folder withIntermediateDirectories:YES attributes:nil error:&error];

	return logs_folder;
}

+ (NSString *) cachedProfileFolder
{
	NSArray* paths = NSSearchPathForDirectoriesInDomains (NSApplicationSupportDirectory, NSUserDomainMask, YES);
	NSString* support_folder = [paths firstObject];

	NSError* error = nil;
	NSString* microblog_folder = [support_folder stringByAppendingPathComponent:@"Micro.blog"];
	[[NSFileManager defaultManager] createDirectoryAtPath:microblog_folder withIntermediateDirectories:YES attributes:nil error:&error];

	NSString* images_folder = [microblog_folder stringByAppendingPathComponent:@"Profile Images"];
	[[NSFileManager defaultManager] createDirectoryAtPath:images_folder withIntermediateDirectories:YES attributes:nil error:&error];

	return images_folder;
}

- (NSString *) cachedProfileFile
{
	NSString* folder = [[self class] cachedProfileFolder];
	NSString* filename = [NSString stringWithFormat:@"%@.tif", self.username];
	return [folder stringByAppendingPathComponent:filename];
}

- (NSString *) profileImageURL
{
	if (self.username.length > 0) {
		return [NSString stringWithFormat:@"https://micro.blog/%@/avatar.jpg", self.username];
		}
	else {
		return nil;
	}
}

- (NSImage *) cachedProfileImage
{
	NSImage* img = [[NSImage alloc] initWithContentsOfFile:[self cachedProfileFile]];
	return img;
}

- (void) saveProfileImage:(NSImage *)image
{
	NSString* file = [self cachedProfileFile];
	NSData* d = [image TIFFRepresentation];
	[d writeToFile:file atomically:NO];
}

+ (void) clearCache
{
	NSString* folder = [self cachedProfileFolder];
	NSArray* filenames = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL];
	for (NSString* filename in filenames) {
		NSString* file = [folder stringByAppendingPathComponent:filename];
		if ([file containsString:@"Micro.blog"] && [[file pathExtension] isEqualToString:@"tif"]) {
			// sanity check the path before deleting anything
			[[NSFileManager defaultManager] removeItemAtPath:file error:NULL];
		}
	}
}

@end
