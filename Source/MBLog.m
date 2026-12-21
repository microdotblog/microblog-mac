//
//  MBLog.m
//  Micro.blog
//
//  Created by Manton Reece on 4/3/24.
//  Copyright © 2024 Micro.blog. All rights reserved.
//

#import "MBLog.h"

@implementation MBLog

- (BOOL) isEqual:(id)object
{
	if (object == self) {
		return YES;
	}
	if (![object isKindOfClass:[MBLog class]]) {
		return NO;
	}
	MBLog* other = object;
	return [self.logID isEqual:other.logID] && [self.date isEqual:other.date] && [self.message isEqual:other.message];
}

- (NSUInteger) hash
{
	return self.logID.hash;
}

@end
