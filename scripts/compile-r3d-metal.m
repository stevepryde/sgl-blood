// SPDX-License-Identifier: MIT OR Apache-2.0
#import <Metal/Metal.h>

// Use the same language and math options as the Direct Metal driver,
// exercising both default macro values and runtime override macro strings.
int main(int argc, char **argv) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            NSLog(@"Metal device unavailable");
            return 1;
        }
        for (int i = 1; i < argc; i++) {
            @autoreleasepool {
                NSArray *args = [@(argv[i]) componentsSeparatedByString:@":"];
                if (args.count < 3) {
                    NSLog(@"invalid spec %@", @(argv[i]));
                    return 1;
                }
                MTLCompileOptions *options = [MTLCompileOptions new];
                options.languageVersion = MTLLanguageVersion3_1;
                options.mathMode = MTLMathModeFast;
                options.preserveInvariance = YES;
                NSString *macroSpec = args[1];
                if (macroSpec.length) {
                    NSMutableDictionary *macros = [NSMutableDictionary new];
                    for (NSString *item in [macroSpec componentsSeparatedByString:@","]) {
                        NSArray *kv = [item componentsSeparatedByString:@"="];
                        if (kv.count != 2) {
                            NSLog(@"invalid macro %@", item);
                            return 1;
                        }
                        macros[kv[0]] = kv[1];
                    }
                    options.preprocessorMacros = macros;
                }
                NSError *error = nil;
                NSString *source = [NSString stringWithContentsOfFile:args[0]
                                                           encoding:NSUTF8StringEncoding error:&error];
                id<MTLLibrary> lib = source ? [device newLibraryWithSource:source options:options error:&error] : nil;
                if (!lib) {
                    NSLog(@"%@ (%@) %@", args[0], macroSpec, error);
                    return 1;
                }
                for (NSUInteger j = 2; j < args.count; j++) {
                    if (![lib newFunctionWithName:args[j]]) {
                        NSLog(@"%@ has no entry %@", args[0], args[j]);
                        return 1;
                    }
                }
            }
        }
    }
    return 0;
}
