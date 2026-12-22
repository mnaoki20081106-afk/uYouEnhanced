#import "ProtoScan.h"

#import <string.h>

// Extension numbers read from the GPBExtensionDescription records of the
// YouTube 21.49.5 binary, checked against a real response to that version:
//   YTIWatchEndpointRoot_watchEndpoint      48687757, ownerDisplayName = 37
//   YTIBrowseEndpointRoot_browseEndpoint    48687626, browseId = 2
//   YTIReelWatchEndpoint_reelWatchEndpoint 139608561
enum
{
    kWatchEndpoint     = 48687757,
    kOwnerDisplayName  = 37,
    kBrowseEndpoint    = 48687626,
    kBrowseID          = 2,
    kReelWatchEndpoint = 139608561,
};

static BOOL ReadVarint(const uint8_t **cursor, const uint8_t *end, uint64_t *value)
{
    uint64_t result = 0;
    for (int shift = 0; shift < 64 && *cursor < end; shift += 7)
    {
        uint8_t byte = *(*cursor)++;
        result |= (uint64_t) (byte & 0x7F) << shift;
        if (!(byte & 0x80))
        {
            *value = result;
            return YES;
        }
    }
    return NO;
}

// Walks one message. Returns NO unless the bytes are a well-formed message, so
// bytes that only look like the tag are not taken for one.
static BOOL ReadStringField(const uint8_t *cursor, const uint8_t *end, uint64_t wanted,
                            NSString **found)
{
    NSString *string = nil;
    while (cursor < end)
    {
        uint64_t tag = 0, length = 0;
        if (!ReadVarint(&cursor, end, &tag) || (tag >> 3) == 0)
            return NO;
        switch (tag & 7)
        {
            case 0:
                if (!ReadVarint(&cursor, end, &length))
                    return NO;
                continue;
            case 1:
                length = 8;
                break;
            case 2:
                if (!ReadVarint(&cursor, end, &length))
                    return NO;
                break;
            case 5:
                length = 4;
                break;
            default:
                return NO;
        }
        if (length > (uint64_t) (end - cursor))
            return NO;
        if ((tag & 7) == 2 && (tag >> 3) == wanted)
            string = [[NSString alloc] initWithBytes:cursor
                                              length:(NSUInteger) length
                                            encoding:NSUTF8StringEncoding];
        cursor += length;
    }
    if (found)
        *found = string;
    return YES;
}

static void EnumerateMessages(NSData *data, uint32_t field, void (^block)(const uint8_t *start,
                                                                         const uint8_t *end))
{
    uint8_t  tag[5];
    size_t   tagLength = 0;
    uint64_t value     = ((uint64_t) field << 3) | 2;
    while (value > 0x7F)
    {
        tag[tagLength++] = (uint8_t) (value & 0x7F) | 0x80;
        value >>= 7;
    }
    tag[tagLength++] = (uint8_t) value;

    const uint8_t *cursor = data.bytes;
    const uint8_t *end    = cursor + data.length;
    while (cursor < end)
    {
        const uint8_t *match = memmem(cursor, (size_t) (end - cursor), tag, tagLength);
        if (!match)
            return;
        const uint8_t *start  = match + tagLength;
        uint64_t       length = 0;
        if (ReadVarint(&start, end, &length) && length <= (uint64_t) (end - start))
            block(start, start + length);
        cursor = match + tagLength;
    }
}

BOOL IsChannelID(NSString *string)
{
    if (string.length != 24 || ![string hasPrefix:@"UC"])
        return NO;
    static NSCharacterSet *others;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        others = [[NSCharacterSet
            characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwx"
                                               @"yz0123456789-_"] invertedSet];
    });
    return [string rangeOfCharacterFromSet:others].location == NSNotFound;
}

NSSet<NSString *> *ChannelIDsInData(NSData *data)
{
    NSMutableSet  *result = [NSMutableSet set];
    const uint8_t *bytes  = data.bytes;
    for (NSUInteger index = 0; index + 24 <= data.length; index++)
    {
        if (bytes[index] != 'U' || bytes[index + 1] != 'C')
            continue;
        NSString *string = [[NSString alloc] initWithBytes:bytes + index
                                                    length:24
                                                  encoding:NSASCIIStringEncoding];
        if (IsChannelID(string))
            [result addObject:string];
    }
    return result;
}

@implementation ProtoScan

+ (instancetype)scanData:(NSData *)data
{
    ProtoScan *scan  = [self new];
    scan->_ownerNames = [NSMutableSet set];
    scan->_channelIDs = [NSMutableSet set];
    if (![data isKindOfClass:[NSData class]] || data.length == 0)
        return scan;

    EnumerateMessages(data, kWatchEndpoint, ^(const uint8_t *start, const uint8_t *end) {
        NSString *name = nil;
        if (ReadStringField(start, end, kOwnerDisplayName, &name) && name.length > 0)
            [scan->_ownerNames addObject:name];
    });
    EnumerateMessages(data, kBrowseEndpoint, ^(const uint8_t *start, const uint8_t *end) {
        NSString *browseID = nil;
        if (ReadStringField(start, end, kBrowseID, &browseID) && IsChannelID(browseID))
            [scan->_channelIDs addObject:browseID];
    });
    EnumerateMessages(data, kReelWatchEndpoint, ^(const uint8_t *start, const uint8_t *end) {
        if (end > start && ReadStringField(start, end, 0, NULL))
            scan->_hasShort = YES;
    });
    return scan;
}

@end
