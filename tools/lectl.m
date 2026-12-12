// lectl — probe/control the MacBook Pro lid "light emitter" (logo) via corebrightnessd.
// Build: clang -fobjc-arc -framework Foundation -F/System/Library/PrivateFrameworks -framework CoreBrightness lectl.m -o lectl
#import <Foundation/Foundation.h>

@interface BrightnessSystemClient : NSObject
- (id)copyPropertyForKey:(NSString *)key;
- (BOOL)setProperty:(id)value forKey:(NSString *)key;
@end

static id parseValue(const char *s) {
    NSString *str = @(s);
    NSData *d = [str dataUsingEncoding:NSUTF8StringEncoding];
    id json = [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingFragmentsAllowed error:nil];
    return json ?: str;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        BrightnessSystemClient *c = [NSClassFromString(@"BrightnessSystemClient") new];
        if (!c) { fprintf(stderr, "no BrightnessSystemClient\n"); return 1; }
        if (argc >= 3 && !strcmp(argv[1], "get")) {
            for (int i = 2; i < argc; i++) {
                id v = [c copyPropertyForKey:@(argv[i])];
                printf("%s = %s\n", argv[i], [[v description] UTF8String] ?: "(null)");
            }
            return 0;
        }
        if (argc == 4 && !strcmp(argv[1], "set")) {
            id v = parseValue(argv[3]);
            BOOL ok = [c setProperty:v forKey:@(argv[2])];
            printf("set %s = %s (%s) -> %s\n", argv[2], [[v description] UTF8String],
                   [NSStringFromClass([v class]) UTF8String], ok ? "OK" : "FAILED");
            return ok ? 0 : 2;
        }
        fprintf(stderr, "usage: lectl get KEY... | lectl set KEY JSONVALUE\n");
        return 64;
    }
}
