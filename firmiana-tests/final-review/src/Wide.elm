module Wide exposing (main)

-- COMPAT-FIX2 1: objects of more than 255 references (Firmiana.Mono.Spill), made by firmiana-tests/final-review/wide.py


type alias W =
    { f000 : String, f001 : String, f002 : String, f003 : String, f004 : String, f005 : String, f006 : String, f007 : String, f008 : String, f009 : String, f010 : String, f011 : String, f012 : String, f013 : String, f014 : String, f015 : String, f016 : String, f017 : String, f018 : String, f019 : String, f020 : String, f021 : String, f022 : String, f023 : String, f024 : String, f025 : String, f026 : String, f027 : String, f028 : String, f029 : String, f030 : String, f031 : String, f032 : String, f033 : String, f034 : String, f035 : String, f036 : String, f037 : String, f038 : String, f039 : String, f040 : String, f041 : String, f042 : String, f043 : String, f044 : String, f045 : String, f046 : String, f047 : String, f048 : String, f049 : String, f050 : String, f051 : String, f052 : String, f053 : String, f054 : String, f055 : String, f056 : String, f057 : String, f058 : String, f059 : String, f060 : String, f061 : String, f062 : String, f063 : String, f064 : String, f065 : String, f066 : String, f067 : String, f068 : String, f069 : String, f070 : String, f071 : String, f072 : String, f073 : String, f074 : String, f075 : String, f076 : String, f077 : String, f078 : String, f079 : String, f080 : String, f081 : String, f082 : String, f083 : String, f084 : String, f085 : String, f086 : String, f087 : String, f088 : String, f089 : String, f090 : String, f091 : String, f092 : String, f093 : String, f094 : String, f095 : String, f096 : String, f097 : String, f098 : String, f099 : String, f100 : String, f101 : String, f102 : String, f103 : String, f104 : String, f105 : String, f106 : String, f107 : String, f108 : String, f109 : String, f110 : String, f111 : String, f112 : String, f113 : String, f114 : String, f115 : String, f116 : String, f117 : String, f118 : String, f119 : String, f120 : String, f121 : String, f122 : String, f123 : String, f124 : String, f125 : String, f126 : String, f127 : String, f128 : String, f129 : String, f130 : String, f131 : String, f132 : String, f133 : String, f134 : String, f135 : String, f136 : String, f137 : String, f138 : String, f139 : String, f140 : String, f141 : String, f142 : String, f143 : String, f144 : String, f145 : String, f146 : String, f147 : String, f148 : String, f149 : String, f150 : String, f151 : String, f152 : String, f153 : String, f154 : String, f155 : String, f156 : String, f157 : String, f158 : String, f159 : String, f160 : String, f161 : String, f162 : String, f163 : String, f164 : String, f165 : String, f166 : String, f167 : String, f168 : String, f169 : String, f170 : String, f171 : String, f172 : String, f173 : String, f174 : String, f175 : String, f176 : String, f177 : String, f178 : String, f179 : String, f180 : String, f181 : String, f182 : String, f183 : String, f184 : String, f185 : String, f186 : String, f187 : String, f188 : String, f189 : String, f190 : String, f191 : String, f192 : String, f193 : String, f194 : String, f195 : String, f196 : String, f197 : String, f198 : String, f199 : String, f200 : String, f201 : String, f202 : String, f203 : String, f204 : String, f205 : String, f206 : String, f207 : String, f208 : String, f209 : String, f210 : String, f211 : String, f212 : String, f213 : String, f214 : String, f215 : String, f216 : String, f217 : String, f218 : String, f219 : String, f220 : String, f221 : String, f222 : String, f223 : String, f224 : String, f225 : String, f226 : String, f227 : String, f228 : String, f229 : String, f230 : String, f231 : String, f232 : String, f233 : String, f234 : String, f235 : String, f236 : String, f237 : String, f238 : String, f239 : String, f240 : String, f241 : String, f242 : String, f243 : String, f244 : String, f245 : String, f246 : String, f247 : String, f248 : String, f249 : String, f250 : String, f251 : String, f252 : String, f253 : String, f254 : String, f255 : String, f256 : String, f257 : String, f258 : String, f259 : String, f260 : String, f261 : String, f262 : String, f263 : String, f264 : String, f265 : String, f266 : String, f267 : String, f268 : String, f269 : String, f270 : String, f271 : String, f272 : String, f273 : String, f274 : String, f275 : String, f276 : String, f277 : String, f278 : String, f279 : String, f280 : String, f281 : String, f282 : String, f283 : String, f284 : String, f285 : String, f286 : String, f287 : String, f288 : String, f289 : String, f290 : String, f291 : String, f292 : String, f293 : String, f294 : String, f295 : String, f296 : String, f297 : String, f298 : String, f299 : String, n : Int, x : Float, more : List Int }


type C
    = C String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String String
    | D Int


type E
    = E Int W (List Int)
    | F (List Int) Int
    | G


wide : Int -> W
wide k =
    { f000 = "a" ++ String.fromInt (k + 0), f001 = "b" ++ String.fromInt (k + 1), f002 = "c" ++ String.fromInt (k + 2), f003 = "d" ++ String.fromInt (k + 3), f004 = "e" ++ String.fromInt (k + 4), f005 = "f" ++ String.fromInt (k + 5), f006 = "g" ++ String.fromInt (k + 6), f007 = "a" ++ String.fromInt (k + 7), f008 = "b" ++ String.fromInt (k + 8), f009 = "c" ++ String.fromInt (k + 9), f010 = "d" ++ String.fromInt (k + 10), f011 = "e" ++ String.fromInt (k + 11), f012 = "f" ++ String.fromInt (k + 12), f013 = "g" ++ String.fromInt (k + 13), f014 = "a" ++ String.fromInt (k + 14), f015 = "b" ++ String.fromInt (k + 15), f016 = "c" ++ String.fromInt (k + 16), f017 = "d" ++ String.fromInt (k + 17), f018 = "e" ++ String.fromInt (k + 18), f019 = "f" ++ String.fromInt (k + 19), f020 = "g" ++ String.fromInt (k + 20), f021 = "a" ++ String.fromInt (k + 21), f022 = "b" ++ String.fromInt (k + 22), f023 = "c" ++ String.fromInt (k + 23), f024 = "d" ++ String.fromInt (k + 24), f025 = "e" ++ String.fromInt (k + 25), f026 = "f" ++ String.fromInt (k + 26), f027 = "g" ++ String.fromInt (k + 27), f028 = "a" ++ String.fromInt (k + 28), f029 = "b" ++ String.fromInt (k + 29), f030 = "c" ++ String.fromInt (k + 30), f031 = "d" ++ String.fromInt (k + 31), f032 = "e" ++ String.fromInt (k + 32), f033 = "f" ++ String.fromInt (k + 33), f034 = "g" ++ String.fromInt (k + 34), f035 = "a" ++ String.fromInt (k + 35), f036 = "b" ++ String.fromInt (k + 36), f037 = "c" ++ String.fromInt (k + 37), f038 = "d" ++ String.fromInt (k + 38), f039 = "e" ++ String.fromInt (k + 39), f040 = "f" ++ String.fromInt (k + 40), f041 = "g" ++ String.fromInt (k + 41), f042 = "a" ++ String.fromInt (k + 42), f043 = "b" ++ String.fromInt (k + 43), f044 = "c" ++ String.fromInt (k + 44), f045 = "d" ++ String.fromInt (k + 45), f046 = "e" ++ String.fromInt (k + 46), f047 = "f" ++ String.fromInt (k + 47), f048 = "g" ++ String.fromInt (k + 48), f049 = "a" ++ String.fromInt (k + 49), f050 = "b" ++ String.fromInt (k + 50), f051 = "c" ++ String.fromInt (k + 51), f052 = "d" ++ String.fromInt (k + 52), f053 = "e" ++ String.fromInt (k + 53), f054 = "f" ++ String.fromInt (k + 54), f055 = "g" ++ String.fromInt (k + 55), f056 = "a" ++ String.fromInt (k + 56), f057 = "b" ++ String.fromInt (k + 57), f058 = "c" ++ String.fromInt (k + 58), f059 = "d" ++ String.fromInt (k + 59), f060 = "e" ++ String.fromInt (k + 60), f061 = "f" ++ String.fromInt (k + 61), f062 = "g" ++ String.fromInt (k + 62), f063 = "a" ++ String.fromInt (k + 63), f064 = "b" ++ String.fromInt (k + 64), f065 = "c" ++ String.fromInt (k + 65), f066 = "d" ++ String.fromInt (k + 66), f067 = "e" ++ String.fromInt (k + 67), f068 = "f" ++ String.fromInt (k + 68), f069 = "g" ++ String.fromInt (k + 69), f070 = "a" ++ String.fromInt (k + 70), f071 = "b" ++ String.fromInt (k + 71), f072 = "c" ++ String.fromInt (k + 72), f073 = "d" ++ String.fromInt (k + 73), f074 = "e" ++ String.fromInt (k + 74), f075 = "f" ++ String.fromInt (k + 75), f076 = "g" ++ String.fromInt (k + 76), f077 = "a" ++ String.fromInt (k + 77), f078 = "b" ++ String.fromInt (k + 78), f079 = "c" ++ String.fromInt (k + 79), f080 = "d" ++ String.fromInt (k + 80), f081 = "e" ++ String.fromInt (k + 81), f082 = "f" ++ String.fromInt (k + 82), f083 = "g" ++ String.fromInt (k + 83), f084 = "a" ++ String.fromInt (k + 84), f085 = "b" ++ String.fromInt (k + 85), f086 = "c" ++ String.fromInt (k + 86), f087 = "d" ++ String.fromInt (k + 87), f088 = "e" ++ String.fromInt (k + 88), f089 = "f" ++ String.fromInt (k + 89), f090 = "g" ++ String.fromInt (k + 90), f091 = "a" ++ String.fromInt (k + 91), f092 = "b" ++ String.fromInt (k + 92), f093 = "c" ++ String.fromInt (k + 93), f094 = "d" ++ String.fromInt (k + 94), f095 = "e" ++ String.fromInt (k + 95), f096 = "f" ++ String.fromInt (k + 96), f097 = "g" ++ String.fromInt (k + 97), f098 = "a" ++ String.fromInt (k + 98), f099 = "b" ++ String.fromInt (k + 99), f100 = "c" ++ String.fromInt (k + 100), f101 = "d" ++ String.fromInt (k + 101), f102 = "e" ++ String.fromInt (k + 102), f103 = "f" ++ String.fromInt (k + 103), f104 = "g" ++ String.fromInt (k + 104), f105 = "a" ++ String.fromInt (k + 105), f106 = "b" ++ String.fromInt (k + 106), f107 = "c" ++ String.fromInt (k + 107), f108 = "d" ++ String.fromInt (k + 108), f109 = "e" ++ String.fromInt (k + 109), f110 = "f" ++ String.fromInt (k + 110), f111 = "g" ++ String.fromInt (k + 111), f112 = "a" ++ String.fromInt (k + 112), f113 = "b" ++ String.fromInt (k + 113), f114 = "c" ++ String.fromInt (k + 114), f115 = "d" ++ String.fromInt (k + 115), f116 = "e" ++ String.fromInt (k + 116), f117 = "f" ++ String.fromInt (k + 117), f118 = "g" ++ String.fromInt (k + 118), f119 = "a" ++ String.fromInt (k + 119), f120 = "b" ++ String.fromInt (k + 120), f121 = "c" ++ String.fromInt (k + 121), f122 = "d" ++ String.fromInt (k + 122), f123 = "e" ++ String.fromInt (k + 123), f124 = "f" ++ String.fromInt (k + 124), f125 = "g" ++ String.fromInt (k + 125), f126 = "a" ++ String.fromInt (k + 126), f127 = "b" ++ String.fromInt (k + 127), f128 = "c" ++ String.fromInt (k + 128), f129 = "d" ++ String.fromInt (k + 129), f130 = "e" ++ String.fromInt (k + 130), f131 = "f" ++ String.fromInt (k + 131), f132 = "g" ++ String.fromInt (k + 132), f133 = "a" ++ String.fromInt (k + 133), f134 = "b" ++ String.fromInt (k + 134), f135 = "c" ++ String.fromInt (k + 135), f136 = "d" ++ String.fromInt (k + 136), f137 = "e" ++ String.fromInt (k + 137), f138 = "f" ++ String.fromInt (k + 138), f139 = "g" ++ String.fromInt (k + 139), f140 = "a" ++ String.fromInt (k + 140), f141 = "b" ++ String.fromInt (k + 141), f142 = "c" ++ String.fromInt (k + 142), f143 = "d" ++ String.fromInt (k + 143), f144 = "e" ++ String.fromInt (k + 144), f145 = "f" ++ String.fromInt (k + 145), f146 = "g" ++ String.fromInt (k + 146), f147 = "a" ++ String.fromInt (k + 147), f148 = "b" ++ String.fromInt (k + 148), f149 = "c" ++ String.fromInt (k + 149), f150 = "d" ++ String.fromInt (k + 150), f151 = "e" ++ String.fromInt (k + 151), f152 = "f" ++ String.fromInt (k + 152), f153 = "g" ++ String.fromInt (k + 153), f154 = "a" ++ String.fromInt (k + 154), f155 = "b" ++ String.fromInt (k + 155), f156 = "c" ++ String.fromInt (k + 156), f157 = "d" ++ String.fromInt (k + 157), f158 = "e" ++ String.fromInt (k + 158), f159 = "f" ++ String.fromInt (k + 159), f160 = "g" ++ String.fromInt (k + 160), f161 = "a" ++ String.fromInt (k + 161), f162 = "b" ++ String.fromInt (k + 162), f163 = "c" ++ String.fromInt (k + 163), f164 = "d" ++ String.fromInt (k + 164), f165 = "e" ++ String.fromInt (k + 165), f166 = "f" ++ String.fromInt (k + 166), f167 = "g" ++ String.fromInt (k + 167), f168 = "a" ++ String.fromInt (k + 168), f169 = "b" ++ String.fromInt (k + 169), f170 = "c" ++ String.fromInt (k + 170), f171 = "d" ++ String.fromInt (k + 171), f172 = "e" ++ String.fromInt (k + 172), f173 = "f" ++ String.fromInt (k + 173), f174 = "g" ++ String.fromInt (k + 174), f175 = "a" ++ String.fromInt (k + 175), f176 = "b" ++ String.fromInt (k + 176), f177 = "c" ++ String.fromInt (k + 177), f178 = "d" ++ String.fromInt (k + 178), f179 = "e" ++ String.fromInt (k + 179), f180 = "f" ++ String.fromInt (k + 180), f181 = "g" ++ String.fromInt (k + 181), f182 = "a" ++ String.fromInt (k + 182), f183 = "b" ++ String.fromInt (k + 183), f184 = "c" ++ String.fromInt (k + 184), f185 = "d" ++ String.fromInt (k + 185), f186 = "e" ++ String.fromInt (k + 186), f187 = "f" ++ String.fromInt (k + 187), f188 = "g" ++ String.fromInt (k + 188), f189 = "a" ++ String.fromInt (k + 189), f190 = "b" ++ String.fromInt (k + 190), f191 = "c" ++ String.fromInt (k + 191), f192 = "d" ++ String.fromInt (k + 192), f193 = "e" ++ String.fromInt (k + 193), f194 = "f" ++ String.fromInt (k + 194), f195 = "g" ++ String.fromInt (k + 195), f196 = "a" ++ String.fromInt (k + 196), f197 = "b" ++ String.fromInt (k + 197), f198 = "c" ++ String.fromInt (k + 198), f199 = "d" ++ String.fromInt (k + 199), f200 = "e" ++ String.fromInt (k + 200), f201 = "f" ++ String.fromInt (k + 201), f202 = "g" ++ String.fromInt (k + 202), f203 = "a" ++ String.fromInt (k + 203), f204 = "b" ++ String.fromInt (k + 204), f205 = "c" ++ String.fromInt (k + 205), f206 = "d" ++ String.fromInt (k + 206), f207 = "e" ++ String.fromInt (k + 207), f208 = "f" ++ String.fromInt (k + 208), f209 = "g" ++ String.fromInt (k + 209), f210 = "a" ++ String.fromInt (k + 210), f211 = "b" ++ String.fromInt (k + 211), f212 = "c" ++ String.fromInt (k + 212), f213 = "d" ++ String.fromInt (k + 213), f214 = "e" ++ String.fromInt (k + 214), f215 = "f" ++ String.fromInt (k + 215), f216 = "g" ++ String.fromInt (k + 216), f217 = "a" ++ String.fromInt (k + 217), f218 = "b" ++ String.fromInt (k + 218), f219 = "c" ++ String.fromInt (k + 219), f220 = "d" ++ String.fromInt (k + 220), f221 = "e" ++ String.fromInt (k + 221), f222 = "f" ++ String.fromInt (k + 222), f223 = "g" ++ String.fromInt (k + 223), f224 = "a" ++ String.fromInt (k + 224), f225 = "b" ++ String.fromInt (k + 225), f226 = "c" ++ String.fromInt (k + 226), f227 = "d" ++ String.fromInt (k + 227), f228 = "e" ++ String.fromInt (k + 228), f229 = "f" ++ String.fromInt (k + 229), f230 = "g" ++ String.fromInt (k + 230), f231 = "a" ++ String.fromInt (k + 231), f232 = "b" ++ String.fromInt (k + 232), f233 = "c" ++ String.fromInt (k + 233), f234 = "d" ++ String.fromInt (k + 234), f235 = "e" ++ String.fromInt (k + 235), f236 = "f" ++ String.fromInt (k + 236), f237 = "g" ++ String.fromInt (k + 237), f238 = "a" ++ String.fromInt (k + 238), f239 = "b" ++ String.fromInt (k + 239), f240 = "c" ++ String.fromInt (k + 240), f241 = "d" ++ String.fromInt (k + 241), f242 = "e" ++ String.fromInt (k + 242), f243 = "f" ++ String.fromInt (k + 243), f244 = "g" ++ String.fromInt (k + 244), f245 = "a" ++ String.fromInt (k + 245), f246 = "b" ++ String.fromInt (k + 246), f247 = "c" ++ String.fromInt (k + 247), f248 = "d" ++ String.fromInt (k + 248), f249 = "e" ++ String.fromInt (k + 249), f250 = "f" ++ String.fromInt (k + 250), f251 = "g" ++ String.fromInt (k + 251), f252 = "a" ++ String.fromInt (k + 252), f253 = "b" ++ String.fromInt (k + 253), f254 = "c" ++ String.fromInt (k + 254), f255 = "d" ++ String.fromInt (k + 255), f256 = "e" ++ String.fromInt (k + 256), f257 = "f" ++ String.fromInt (k + 257), f258 = "g" ++ String.fromInt (k + 258), f259 = "a" ++ String.fromInt (k + 259), f260 = "b" ++ String.fromInt (k + 260), f261 = "c" ++ String.fromInt (k + 261), f262 = "d" ++ String.fromInt (k + 262), f263 = "e" ++ String.fromInt (k + 263), f264 = "f" ++ String.fromInt (k + 264), f265 = "g" ++ String.fromInt (k + 265), f266 = "a" ++ String.fromInt (k + 266), f267 = "b" ++ String.fromInt (k + 267), f268 = "c" ++ String.fromInt (k + 268), f269 = "d" ++ String.fromInt (k + 269), f270 = "e" ++ String.fromInt (k + 270), f271 = "f" ++ String.fromInt (k + 271), f272 = "g" ++ String.fromInt (k + 272), f273 = "a" ++ String.fromInt (k + 273), f274 = "b" ++ String.fromInt (k + 274), f275 = "c" ++ String.fromInt (k + 275), f276 = "d" ++ String.fromInt (k + 276), f277 = "e" ++ String.fromInt (k + 277), f278 = "f" ++ String.fromInt (k + 278), f279 = "g" ++ String.fromInt (k + 279), f280 = "a" ++ String.fromInt (k + 280), f281 = "b" ++ String.fromInt (k + 281), f282 = "c" ++ String.fromInt (k + 282), f283 = "d" ++ String.fromInt (k + 283), f284 = "e" ++ String.fromInt (k + 284), f285 = "f" ++ String.fromInt (k + 285), f286 = "g" ++ String.fromInt (k + 286), f287 = "a" ++ String.fromInt (k + 287), f288 = "b" ++ String.fromInt (k + 288), f289 = "c" ++ String.fromInt (k + 289), f290 = "d" ++ String.fromInt (k + 290), f291 = "e" ++ String.fromInt (k + 291), f292 = "f" ++ String.fromInt (k + 292), f293 = "g" ++ String.fromInt (k + 293), f294 = "a" ++ String.fromInt (k + 294), f295 = "b" ++ String.fromInt (k + 295), f296 = "c" ++ String.fromInt (k + 296), f297 = "d" ++ String.fromInt (k + 297), f298 = "e" ++ String.fromInt (k + 298), f299 = "f" ++ String.fromInt (k + 299), n = k, x = 0.5, more = List.range k (k + 2) }


con : Int -> C
con k =
    C ("a" ++ String.fromInt (k + 0)) ("b" ++ String.fromInt (k + 1)) ("c" ++ String.fromInt (k + 2)) ("d" ++ String.fromInt (k + 3)) ("e" ++ String.fromInt (k + 4)) ("f" ++ String.fromInt (k + 5)) ("g" ++ String.fromInt (k + 6)) ("a" ++ String.fromInt (k + 7)) ("b" ++ String.fromInt (k + 8)) ("c" ++ String.fromInt (k + 9)) ("d" ++ String.fromInt (k + 10)) ("e" ++ String.fromInt (k + 11)) ("f" ++ String.fromInt (k + 12)) ("g" ++ String.fromInt (k + 13)) ("a" ++ String.fromInt (k + 14)) ("b" ++ String.fromInt (k + 15)) ("c" ++ String.fromInt (k + 16)) ("d" ++ String.fromInt (k + 17)) ("e" ++ String.fromInt (k + 18)) ("f" ++ String.fromInt (k + 19)) ("g" ++ String.fromInt (k + 20)) ("a" ++ String.fromInt (k + 21)) ("b" ++ String.fromInt (k + 22)) ("c" ++ String.fromInt (k + 23)) ("d" ++ String.fromInt (k + 24)) ("e" ++ String.fromInt (k + 25)) ("f" ++ String.fromInt (k + 26)) ("g" ++ String.fromInt (k + 27)) ("a" ++ String.fromInt (k + 28)) ("b" ++ String.fromInt (k + 29)) ("c" ++ String.fromInt (k + 30)) ("d" ++ String.fromInt (k + 31)) ("e" ++ String.fromInt (k + 32)) ("f" ++ String.fromInt (k + 33)) ("g" ++ String.fromInt (k + 34)) ("a" ++ String.fromInt (k + 35)) ("b" ++ String.fromInt (k + 36)) ("c" ++ String.fromInt (k + 37)) ("d" ++ String.fromInt (k + 38)) ("e" ++ String.fromInt (k + 39)) ("f" ++ String.fromInt (k + 40)) ("g" ++ String.fromInt (k + 41)) ("a" ++ String.fromInt (k + 42)) ("b" ++ String.fromInt (k + 43)) ("c" ++ String.fromInt (k + 44)) ("d" ++ String.fromInt (k + 45)) ("e" ++ String.fromInt (k + 46)) ("f" ++ String.fromInt (k + 47)) ("g" ++ String.fromInt (k + 48)) ("a" ++ String.fromInt (k + 49)) ("b" ++ String.fromInt (k + 50)) ("c" ++ String.fromInt (k + 51)) ("d" ++ String.fromInt (k + 52)) ("e" ++ String.fromInt (k + 53)) ("f" ++ String.fromInt (k + 54)) ("g" ++ String.fromInt (k + 55)) ("a" ++ String.fromInt (k + 56)) ("b" ++ String.fromInt (k + 57)) ("c" ++ String.fromInt (k + 58)) ("d" ++ String.fromInt (k + 59)) ("e" ++ String.fromInt (k + 60)) ("f" ++ String.fromInt (k + 61)) ("g" ++ String.fromInt (k + 62)) ("a" ++ String.fromInt (k + 63)) ("b" ++ String.fromInt (k + 64)) ("c" ++ String.fromInt (k + 65)) ("d" ++ String.fromInt (k + 66)) ("e" ++ String.fromInt (k + 67)) ("f" ++ String.fromInt (k + 68)) ("g" ++ String.fromInt (k + 69)) ("a" ++ String.fromInt (k + 70)) ("b" ++ String.fromInt (k + 71)) ("c" ++ String.fromInt (k + 72)) ("d" ++ String.fromInt (k + 73)) ("e" ++ String.fromInt (k + 74)) ("f" ++ String.fromInt (k + 75)) ("g" ++ String.fromInt (k + 76)) ("a" ++ String.fromInt (k + 77)) ("b" ++ String.fromInt (k + 78)) ("c" ++ String.fromInt (k + 79)) ("d" ++ String.fromInt (k + 80)) ("e" ++ String.fromInt (k + 81)) ("f" ++ String.fromInt (k + 82)) ("g" ++ String.fromInt (k + 83)) ("a" ++ String.fromInt (k + 84)) ("b" ++ String.fromInt (k + 85)) ("c" ++ String.fromInt (k + 86)) ("d" ++ String.fromInt (k + 87)) ("e" ++ String.fromInt (k + 88)) ("f" ++ String.fromInt (k + 89)) ("g" ++ String.fromInt (k + 90)) ("a" ++ String.fromInt (k + 91)) ("b" ++ String.fromInt (k + 92)) ("c" ++ String.fromInt (k + 93)) ("d" ++ String.fromInt (k + 94)) ("e" ++ String.fromInt (k + 95)) ("f" ++ String.fromInt (k + 96)) ("g" ++ String.fromInt (k + 97)) ("a" ++ String.fromInt (k + 98)) ("b" ++ String.fromInt (k + 99)) ("c" ++ String.fromInt (k + 100)) ("d" ++ String.fromInt (k + 101)) ("e" ++ String.fromInt (k + 102)) ("f" ++ String.fromInt (k + 103)) ("g" ++ String.fromInt (k + 104)) ("a" ++ String.fromInt (k + 105)) ("b" ++ String.fromInt (k + 106)) ("c" ++ String.fromInt (k + 107)) ("d" ++ String.fromInt (k + 108)) ("e" ++ String.fromInt (k + 109)) ("f" ++ String.fromInt (k + 110)) ("g" ++ String.fromInt (k + 111)) ("a" ++ String.fromInt (k + 112)) ("b" ++ String.fromInt (k + 113)) ("c" ++ String.fromInt (k + 114)) ("d" ++ String.fromInt (k + 115)) ("e" ++ String.fromInt (k + 116)) ("f" ++ String.fromInt (k + 117)) ("g" ++ String.fromInt (k + 118)) ("a" ++ String.fromInt (k + 119)) ("b" ++ String.fromInt (k + 120)) ("c" ++ String.fromInt (k + 121)) ("d" ++ String.fromInt (k + 122)) ("e" ++ String.fromInt (k + 123)) ("f" ++ String.fromInt (k + 124)) ("g" ++ String.fromInt (k + 125)) ("a" ++ String.fromInt (k + 126)) ("b" ++ String.fromInt (k + 127)) ("c" ++ String.fromInt (k + 128)) ("d" ++ String.fromInt (k + 129)) ("e" ++ String.fromInt (k + 130)) ("f" ++ String.fromInt (k + 131)) ("g" ++ String.fromInt (k + 132)) ("a" ++ String.fromInt (k + 133)) ("b" ++ String.fromInt (k + 134)) ("c" ++ String.fromInt (k + 135)) ("d" ++ String.fromInt (k + 136)) ("e" ++ String.fromInt (k + 137)) ("f" ++ String.fromInt (k + 138)) ("g" ++ String.fromInt (k + 139)) ("a" ++ String.fromInt (k + 140)) ("b" ++ String.fromInt (k + 141)) ("c" ++ String.fromInt (k + 142)) ("d" ++ String.fromInt (k + 143)) ("e" ++ String.fromInt (k + 144)) ("f" ++ String.fromInt (k + 145)) ("g" ++ String.fromInt (k + 146)) ("a" ++ String.fromInt (k + 147)) ("b" ++ String.fromInt (k + 148)) ("c" ++ String.fromInt (k + 149)) ("d" ++ String.fromInt (k + 150)) ("e" ++ String.fromInt (k + 151)) ("f" ++ String.fromInt (k + 152)) ("g" ++ String.fromInt (k + 153)) ("a" ++ String.fromInt (k + 154)) ("b" ++ String.fromInt (k + 155)) ("c" ++ String.fromInt (k + 156)) ("d" ++ String.fromInt (k + 157)) ("e" ++ String.fromInt (k + 158)) ("f" ++ String.fromInt (k + 159)) ("g" ++ String.fromInt (k + 160)) ("a" ++ String.fromInt (k + 161)) ("b" ++ String.fromInt (k + 162)) ("c" ++ String.fromInt (k + 163)) ("d" ++ String.fromInt (k + 164)) ("e" ++ String.fromInt (k + 165)) ("f" ++ String.fromInt (k + 166)) ("g" ++ String.fromInt (k + 167)) ("a" ++ String.fromInt (k + 168)) ("b" ++ String.fromInt (k + 169)) ("c" ++ String.fromInt (k + 170)) ("d" ++ String.fromInt (k + 171)) ("e" ++ String.fromInt (k + 172)) ("f" ++ String.fromInt (k + 173)) ("g" ++ String.fromInt (k + 174)) ("a" ++ String.fromInt (k + 175)) ("b" ++ String.fromInt (k + 176)) ("c" ++ String.fromInt (k + 177)) ("d" ++ String.fromInt (k + 178)) ("e" ++ String.fromInt (k + 179)) ("f" ++ String.fromInt (k + 180)) ("g" ++ String.fromInt (k + 181)) ("a" ++ String.fromInt (k + 182)) ("b" ++ String.fromInt (k + 183)) ("c" ++ String.fromInt (k + 184)) ("d" ++ String.fromInt (k + 185)) ("e" ++ String.fromInt (k + 186)) ("f" ++ String.fromInt (k + 187)) ("g" ++ String.fromInt (k + 188)) ("a" ++ String.fromInt (k + 189)) ("b" ++ String.fromInt (k + 190)) ("c" ++ String.fromInt (k + 191)) ("d" ++ String.fromInt (k + 192)) ("e" ++ String.fromInt (k + 193)) ("f" ++ String.fromInt (k + 194)) ("g" ++ String.fromInt (k + 195)) ("a" ++ String.fromInt (k + 196)) ("b" ++ String.fromInt (k + 197)) ("c" ++ String.fromInt (k + 198)) ("d" ++ String.fromInt (k + 199)) ("e" ++ String.fromInt (k + 200)) ("f" ++ String.fromInt (k + 201)) ("g" ++ String.fromInt (k + 202)) ("a" ++ String.fromInt (k + 203)) ("b" ++ String.fromInt (k + 204)) ("c" ++ String.fromInt (k + 205)) ("d" ++ String.fromInt (k + 206)) ("e" ++ String.fromInt (k + 207)) ("f" ++ String.fromInt (k + 208)) ("g" ++ String.fromInt (k + 209)) ("a" ++ String.fromInt (k + 210)) ("b" ++ String.fromInt (k + 211)) ("c" ++ String.fromInt (k + 212)) ("d" ++ String.fromInt (k + 213)) ("e" ++ String.fromInt (k + 214)) ("f" ++ String.fromInt (k + 215)) ("g" ++ String.fromInt (k + 216)) ("a" ++ String.fromInt (k + 217)) ("b" ++ String.fromInt (k + 218)) ("c" ++ String.fromInt (k + 219)) ("d" ++ String.fromInt (k + 220)) ("e" ++ String.fromInt (k + 221)) ("f" ++ String.fromInt (k + 222)) ("g" ++ String.fromInt (k + 223)) ("a" ++ String.fromInt (k + 224)) ("b" ++ String.fromInt (k + 225)) ("c" ++ String.fromInt (k + 226)) ("d" ++ String.fromInt (k + 227)) ("e" ++ String.fromInt (k + 228)) ("f" ++ String.fromInt (k + 229)) ("g" ++ String.fromInt (k + 230)) ("a" ++ String.fromInt (k + 231)) ("b" ++ String.fromInt (k + 232)) ("c" ++ String.fromInt (k + 233)) ("d" ++ String.fromInt (k + 234)) ("e" ++ String.fromInt (k + 235)) ("f" ++ String.fromInt (k + 236)) ("g" ++ String.fromInt (k + 237)) ("a" ++ String.fromInt (k + 238)) ("b" ++ String.fromInt (k + 239)) ("c" ++ String.fromInt (k + 240)) ("d" ++ String.fromInt (k + 241)) ("e" ++ String.fromInt (k + 242)) ("f" ++ String.fromInt (k + 243)) ("g" ++ String.fromInt (k + 244)) ("a" ++ String.fromInt (k + 245)) ("b" ++ String.fromInt (k + 246)) ("c" ++ String.fromInt (k + 247)) ("d" ++ String.fromInt (k + 248)) ("e" ++ String.fromInt (k + 249)) ("f" ++ String.fromInt (k + 250)) ("g" ++ String.fromInt (k + 251)) ("a" ++ String.fromInt (k + 252)) ("b" ++ String.fromInt (k + 253)) ("c" ++ String.fromInt (k + 254)) ("d" ++ String.fromInt (k + 255)) ("e" ++ String.fromInt (k + 256)) ("f" ++ String.fromInt (k + 257)) ("g" ++ String.fromInt (k + 258)) ("a" ++ String.fromInt (k + 259)) ("b" ++ String.fromInt (k + 260)) ("c" ++ String.fromInt (k + 261)) ("d" ++ String.fromInt (k + 262)) ("e" ++ String.fromInt (k + 263)) ("f" ++ String.fromInt (k + 264)) ("g" ++ String.fromInt (k + 265)) ("a" ++ String.fromInt (k + 266)) ("b" ++ String.fromInt (k + 267)) ("c" ++ String.fromInt (k + 268)) ("d" ++ String.fromInt (k + 269)) ("e" ++ String.fromInt (k + 270)) ("f" ++ String.fromInt (k + 271)) ("g" ++ String.fromInt (k + 272)) ("a" ++ String.fromInt (k + 273)) ("b" ++ String.fromInt (k + 274)) ("c" ++ String.fromInt (k + 275)) ("d" ++ String.fromInt (k + 276)) ("e" ++ String.fromInt (k + 277)) ("f" ++ String.fromInt (k + 278)) ("g" ++ String.fromInt (k + 279)) ("a" ++ String.fromInt (k + 280)) ("b" ++ String.fromInt (k + 281)) ("c" ++ String.fromInt (k + 282)) ("d" ++ String.fromInt (k + 283)) ("e" ++ String.fromInt (k + 284)) ("f" ++ String.fromInt (k + 285)) ("g" ++ String.fromInt (k + 286)) ("a" ++ String.fromInt (k + 287)) ("b" ++ String.fromInt (k + 288)) ("c" ++ String.fromInt (k + 289)) ("d" ++ String.fromInt (k + 290)) ("e" ++ String.fromInt (k + 291)) ("f" ++ String.fromInt (k + 292)) ("g" ++ String.fromInt (k + 293)) ("a" ++ String.fromInt (k + 294)) ("b" ++ String.fromInt (k + 295)) ("c" ++ String.fromInt (k + 296)) ("d" ++ String.fromInt (k + 297)) ("e" ++ String.fromInt (k + 298)) ("f" ++ String.fromInt (k + 299))


up : W -> W
up w =
    { w | f000 = w.f299 ++ "u", f254 = w.f000, f255 = w.f254 ++ "v", f299 = w.f256, n = w.n + 1, more = w.n :: w.more }


small : W -> String
small w =
    String.join "," [ w.f000, w.f001, w.f252, w.f253, w.f254, w.f255, w.f256, w.f298, w.f299, String.fromInt w.n, String.fromFloat w.x, String.join "." (List.map String.fromInt w.more) ]


showC : C -> String
showC c =
    case c of
        C a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 a20 a21 a22 a23 a24 a25 a26 a27 a28 a29 a30 a31 a32 a33 a34 a35 a36 a37 a38 a39 a40 a41 a42 a43 a44 a45 a46 a47 a48 a49 a50 a51 a52 a53 a54 a55 a56 a57 a58 a59 a60 a61 a62 a63 a64 a65 a66 a67 a68 a69 a70 a71 a72 a73 a74 a75 a76 a77 a78 a79 a80 a81 a82 a83 a84 a85 a86 a87 a88 a89 a90 a91 a92 a93 a94 a95 a96 a97 a98 a99 a100 a101 a102 a103 a104 a105 a106 a107 a108 a109 a110 a111 a112 a113 a114 a115 a116 a117 a118 a119 a120 a121 a122 a123 a124 a125 a126 a127 a128 a129 a130 a131 a132 a133 a134 a135 a136 a137 a138 a139 a140 a141 a142 a143 a144 a145 a146 a147 a148 a149 a150 a151 a152 a153 a154 a155 a156 a157 a158 a159 a160 a161 a162 a163 a164 a165 a166 a167 a168 a169 a170 a171 a172 a173 a174 a175 a176 a177 a178 a179 a180 a181 a182 a183 a184 a185 a186 a187 a188 a189 a190 a191 a192 a193 a194 a195 a196 a197 a198 a199 a200 a201 a202 a203 a204 a205 a206 a207 a208 a209 a210 a211 a212 a213 a214 a215 a216 a217 a218 a219 a220 a221 a222 a223 a224 a225 a226 a227 a228 a229 a230 a231 a232 a233 a234 a235 a236 a237 a238 a239 a240 a241 a242 a243 a244 a245 a246 a247 a248 a249 a250 a251 a252 a253 a254 a255 a256 a257 a258 a259 a260 a261 a262 a263 a264 a265 a266 a267 a268 a269 a270 a271 a272 a273 a274 a275 a276 a277 a278 a279 a280 a281 a282 a283 a284 a285 a286 a287 a288 a289 a290 a291 a292 a293 a294 a295 a296 a297 a298 a299 ->
            a0 ++ a1 ++ a253 ++ a254 ++ a255 ++ a256 ++ a298 ++ a299

        D i ->
            String.fromInt i


turn : C -> C
turn c =
    case c of
        C a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 a20 a21 a22 a23 a24 a25 a26 a27 a28 a29 a30 a31 a32 a33 a34 a35 a36 a37 a38 a39 a40 a41 a42 a43 a44 a45 a46 a47 a48 a49 a50 a51 a52 a53 a54 a55 a56 a57 a58 a59 a60 a61 a62 a63 a64 a65 a66 a67 a68 a69 a70 a71 a72 a73 a74 a75 a76 a77 a78 a79 a80 a81 a82 a83 a84 a85 a86 a87 a88 a89 a90 a91 a92 a93 a94 a95 a96 a97 a98 a99 a100 a101 a102 a103 a104 a105 a106 a107 a108 a109 a110 a111 a112 a113 a114 a115 a116 a117 a118 a119 a120 a121 a122 a123 a124 a125 a126 a127 a128 a129 a130 a131 a132 a133 a134 a135 a136 a137 a138 a139 a140 a141 a142 a143 a144 a145 a146 a147 a148 a149 a150 a151 a152 a153 a154 a155 a156 a157 a158 a159 a160 a161 a162 a163 a164 a165 a166 a167 a168 a169 a170 a171 a172 a173 a174 a175 a176 a177 a178 a179 a180 a181 a182 a183 a184 a185 a186 a187 a188 a189 a190 a191 a192 a193 a194 a195 a196 a197 a198 a199 a200 a201 a202 a203 a204 a205 a206 a207 a208 a209 a210 a211 a212 a213 a214 a215 a216 a217 a218 a219 a220 a221 a222 a223 a224 a225 a226 a227 a228 a229 a230 a231 a232 a233 a234 a235 a236 a237 a238 a239 a240 a241 a242 a243 a244 a245 a246 a247 a248 a249 a250 a251 a252 a253 a254 a255 a256 a257 a258 a259 a260 a261 a262 a263 a264 a265 a266 a267 a268 a269 a270 a271 a272 a273 a274 a275 a276 a277 a278 a279 a280 a281 a282 a283 a284 a285 a286 a287 a288 a289 a290 a291 a292 a293 a294 a295 a296 a297 a298 a299 ->
            C a299 a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 a20 a21 a22 a23 a24 a25 a26 a27 a28 a29 a30 a31 a32 a33 a34 a35 a36 a37 a38 a39 a40 a41 a42 a43 a44 a45 a46 a47 a48 a49 a50 a51 a52 a53 a54 a55 a56 a57 a58 a59 a60 a61 a62 a63 a64 a65 a66 a67 a68 a69 a70 a71 a72 a73 a74 a75 a76 a77 a78 a79 a80 a81 a82 a83 a84 a85 a86 a87 a88 a89 a90 a91 a92 a93 a94 a95 a96 a97 a98 a99 a100 a101 a102 a103 a104 a105 a106 a107 a108 a109 a110 a111 a112 a113 a114 a115 a116 a117 a118 a119 a120 a121 a122 a123 a124 a125 a126 a127 a128 a129 a130 a131 a132 a133 a134 a135 a136 a137 a138 a139 a140 a141 a142 a143 a144 a145 a146 a147 a148 a149 a150 a151 a152 a153 a154 a155 a156 a157 a158 a159 a160 a161 a162 a163 a164 a165 a166 a167 a168 a169 a170 a171 a172 a173 a174 a175 a176 a177 a178 a179 a180 a181 a182 a183 a184 a185 a186 a187 a188 a189 a190 a191 a192 a193 a194 a195 a196 a197 a198 a199 a200 a201 a202 a203 a204 a205 a206 a207 a208 a209 a210 a211 a212 a213 a214 a215 a216 a217 a218 a219 a220 a221 a222 a223 a224 a225 a226 a227 a228 a229 a230 a231 a232 a233 a234 a235 a236 a237 a238 a239 a240 a241 a242 a243 a244 a245 a246 a247 a248 a249 a250 a251 a252 a253 a254 a255 a256 a257 a258 a259 a260 a261 a262 a263 a264 a265 a266 a267 a268 a269 a270 a271 a272 a273 a274 a275 a276 a277 a278 a279 a280 a281 a282 a283 a284 a285 a286 a287 a288 a289 a290 a291 a292 a293 a294 a295 a296 a297 a298

        D i ->
            D (i + 1)


-- the inner list cell is taken apart and built again beside the wide cell
step : E -> E
step e =
    case e of
        E i w (y :: ys) ->
            if i > 3 then
                F (y + i :: ys) w.n

            else
                E (i + 1) (up w) (y + 1 :: ys)

        E i w [] ->
            E (i + 2) w [ i ]

        F (y :: ys) k ->
            E 0 (wide k) (k :: y :: ys)

        F [] _ ->
            G

        G ->
            E 0 (wide 9) []


showE : E -> String
showE e =
    case e of
        E i w xs ->
            "E" ++ String.fromInt i ++ small w ++ String.join "." (List.map String.fromInt xs)

        F xs k ->
            "F" ++ String.join "." (List.map String.fromInt xs) ++ String.fromInt k

        G ->
            "G"


times : Int -> (a -> a) -> a -> a
times k f x =
    if k <= 0 then
        x

    else
        times (k - 1) f (f x)


log : String -> Bool
log s =
    Debug.log s False


closure : Int -> Int -> String
closure k =
    let
        v0 =
            String.fromInt (k + 0)

        v1 =
            String.fromInt (k + 1)

        v2 =
            String.fromInt (k + 2)

        v3 =
            String.fromInt (k + 3)

        v4 =
            String.fromInt (k + 4)

        v5 =
            String.fromInt (k + 5)

        v6 =
            String.fromInt (k + 6)

        v7 =
            String.fromInt (k + 7)

        v8 =
            String.fromInt (k + 8)

        v9 =
            String.fromInt (k + 9)

        v10 =
            String.fromInt (k + 10)

        v11 =
            String.fromInt (k + 11)

        v12 =
            String.fromInt (k + 12)

        v13 =
            String.fromInt (k + 13)

        v14 =
            String.fromInt (k + 14)

        v15 =
            String.fromInt (k + 15)

        v16 =
            String.fromInt (k + 16)

        v17 =
            String.fromInt (k + 17)

        v18 =
            String.fromInt (k + 18)

        v19 =
            String.fromInt (k + 19)

        v20 =
            String.fromInt (k + 20)

        v21 =
            String.fromInt (k + 21)

        v22 =
            String.fromInt (k + 22)

        v23 =
            String.fromInt (k + 23)

        v24 =
            String.fromInt (k + 24)

        v25 =
            String.fromInt (k + 25)

        v26 =
            String.fromInt (k + 26)

        v27 =
            String.fromInt (k + 27)

        v28 =
            String.fromInt (k + 28)

        v29 =
            String.fromInt (k + 29)

        v30 =
            String.fromInt (k + 30)

        v31 =
            String.fromInt (k + 31)

        v32 =
            String.fromInt (k + 32)

        v33 =
            String.fromInt (k + 33)

        v34 =
            String.fromInt (k + 34)

        v35 =
            String.fromInt (k + 35)

        v36 =
            String.fromInt (k + 36)

        v37 =
            String.fromInt (k + 37)

        v38 =
            String.fromInt (k + 38)

        v39 =
            String.fromInt (k + 39)

        v40 =
            String.fromInt (k + 40)

        v41 =
            String.fromInt (k + 41)

        v42 =
            String.fromInt (k + 42)

        v43 =
            String.fromInt (k + 43)

        v44 =
            String.fromInt (k + 44)

        v45 =
            String.fromInt (k + 45)

        v46 =
            String.fromInt (k + 46)

        v47 =
            String.fromInt (k + 47)

        v48 =
            String.fromInt (k + 48)

        v49 =
            String.fromInt (k + 49)

        v50 =
            String.fromInt (k + 50)

        v51 =
            String.fromInt (k + 51)

        v52 =
            String.fromInt (k + 52)

        v53 =
            String.fromInt (k + 53)

        v54 =
            String.fromInt (k + 54)

        v55 =
            String.fromInt (k + 55)

        v56 =
            String.fromInt (k + 56)

        v57 =
            String.fromInt (k + 57)

        v58 =
            String.fromInt (k + 58)

        v59 =
            String.fromInt (k + 59)

        v60 =
            String.fromInt (k + 60)

        v61 =
            String.fromInt (k + 61)

        v62 =
            String.fromInt (k + 62)

        v63 =
            String.fromInt (k + 63)

        v64 =
            String.fromInt (k + 64)

        v65 =
            String.fromInt (k + 65)

        v66 =
            String.fromInt (k + 66)

        v67 =
            String.fromInt (k + 67)

        v68 =
            String.fromInt (k + 68)

        v69 =
            String.fromInt (k + 69)

        v70 =
            String.fromInt (k + 70)

        v71 =
            String.fromInt (k + 71)

        v72 =
            String.fromInt (k + 72)

        v73 =
            String.fromInt (k + 73)

        v74 =
            String.fromInt (k + 74)

        v75 =
            String.fromInt (k + 75)

        v76 =
            String.fromInt (k + 76)

        v77 =
            String.fromInt (k + 77)

        v78 =
            String.fromInt (k + 78)

        v79 =
            String.fromInt (k + 79)

        v80 =
            String.fromInt (k + 80)

        v81 =
            String.fromInt (k + 81)

        v82 =
            String.fromInt (k + 82)

        v83 =
            String.fromInt (k + 83)

        v84 =
            String.fromInt (k + 84)

        v85 =
            String.fromInt (k + 85)

        v86 =
            String.fromInt (k + 86)

        v87 =
            String.fromInt (k + 87)

        v88 =
            String.fromInt (k + 88)

        v89 =
            String.fromInt (k + 89)

        v90 =
            String.fromInt (k + 90)

        v91 =
            String.fromInt (k + 91)

        v92 =
            String.fromInt (k + 92)

        v93 =
            String.fromInt (k + 93)

        v94 =
            String.fromInt (k + 94)

        v95 =
            String.fromInt (k + 95)

        v96 =
            String.fromInt (k + 96)

        v97 =
            String.fromInt (k + 97)

        v98 =
            String.fromInt (k + 98)

        v99 =
            String.fromInt (k + 99)

        v100 =
            String.fromInt (k + 100)

        v101 =
            String.fromInt (k + 101)

        v102 =
            String.fromInt (k + 102)

        v103 =
            String.fromInt (k + 103)

        v104 =
            String.fromInt (k + 104)

        v105 =
            String.fromInt (k + 105)

        v106 =
            String.fromInt (k + 106)

        v107 =
            String.fromInt (k + 107)

        v108 =
            String.fromInt (k + 108)

        v109 =
            String.fromInt (k + 109)

        v110 =
            String.fromInt (k + 110)

        v111 =
            String.fromInt (k + 111)

        v112 =
            String.fromInt (k + 112)

        v113 =
            String.fromInt (k + 113)

        v114 =
            String.fromInt (k + 114)

        v115 =
            String.fromInt (k + 115)

        v116 =
            String.fromInt (k + 116)

        v117 =
            String.fromInt (k + 117)

        v118 =
            String.fromInt (k + 118)

        v119 =
            String.fromInt (k + 119)

        v120 =
            String.fromInt (k + 120)

        v121 =
            String.fromInt (k + 121)

        v122 =
            String.fromInt (k + 122)

        v123 =
            String.fromInt (k + 123)

        v124 =
            String.fromInt (k + 124)

        v125 =
            String.fromInt (k + 125)

        v126 =
            String.fromInt (k + 126)

        v127 =
            String.fromInt (k + 127)

        v128 =
            String.fromInt (k + 128)

        v129 =
            String.fromInt (k + 129)

        v130 =
            String.fromInt (k + 130)

        v131 =
            String.fromInt (k + 131)

        v132 =
            String.fromInt (k + 132)

        v133 =
            String.fromInt (k + 133)

        v134 =
            String.fromInt (k + 134)

        v135 =
            String.fromInt (k + 135)

        v136 =
            String.fromInt (k + 136)

        v137 =
            String.fromInt (k + 137)

        v138 =
            String.fromInt (k + 138)

        v139 =
            String.fromInt (k + 139)

        v140 =
            String.fromInt (k + 140)

        v141 =
            String.fromInt (k + 141)

        v142 =
            String.fromInt (k + 142)

        v143 =
            String.fromInt (k + 143)

        v144 =
            String.fromInt (k + 144)

        v145 =
            String.fromInt (k + 145)

        v146 =
            String.fromInt (k + 146)

        v147 =
            String.fromInt (k + 147)

        v148 =
            String.fromInt (k + 148)

        v149 =
            String.fromInt (k + 149)

        v150 =
            String.fromInt (k + 150)

        v151 =
            String.fromInt (k + 151)

        v152 =
            String.fromInt (k + 152)

        v153 =
            String.fromInt (k + 153)

        v154 =
            String.fromInt (k + 154)

        v155 =
            String.fromInt (k + 155)

        v156 =
            String.fromInt (k + 156)

        v157 =
            String.fromInt (k + 157)

        v158 =
            String.fromInt (k + 158)

        v159 =
            String.fromInt (k + 159)

        v160 =
            String.fromInt (k + 160)

        v161 =
            String.fromInt (k + 161)

        v162 =
            String.fromInt (k + 162)

        v163 =
            String.fromInt (k + 163)

        v164 =
            String.fromInt (k + 164)

        v165 =
            String.fromInt (k + 165)

        v166 =
            String.fromInt (k + 166)

        v167 =
            String.fromInt (k + 167)

        v168 =
            String.fromInt (k + 168)

        v169 =
            String.fromInt (k + 169)

        v170 =
            String.fromInt (k + 170)

        v171 =
            String.fromInt (k + 171)

        v172 =
            String.fromInt (k + 172)

        v173 =
            String.fromInt (k + 173)

        v174 =
            String.fromInt (k + 174)

        v175 =
            String.fromInt (k + 175)

        v176 =
            String.fromInt (k + 176)

        v177 =
            String.fromInt (k + 177)

        v178 =
            String.fromInt (k + 178)

        v179 =
            String.fromInt (k + 179)

        v180 =
            String.fromInt (k + 180)

        v181 =
            String.fromInt (k + 181)

        v182 =
            String.fromInt (k + 182)

        v183 =
            String.fromInt (k + 183)

        v184 =
            String.fromInt (k + 184)

        v185 =
            String.fromInt (k + 185)

        v186 =
            String.fromInt (k + 186)

        v187 =
            String.fromInt (k + 187)

        v188 =
            String.fromInt (k + 188)

        v189 =
            String.fromInt (k + 189)

        v190 =
            String.fromInt (k + 190)

        v191 =
            String.fromInt (k + 191)

        v192 =
            String.fromInt (k + 192)

        v193 =
            String.fromInt (k + 193)

        v194 =
            String.fromInt (k + 194)

        v195 =
            String.fromInt (k + 195)

        v196 =
            String.fromInt (k + 196)

        v197 =
            String.fromInt (k + 197)

        v198 =
            String.fromInt (k + 198)

        v199 =
            String.fromInt (k + 199)

        v200 =
            String.fromInt (k + 200)

        v201 =
            String.fromInt (k + 201)

        v202 =
            String.fromInt (k + 202)

        v203 =
            String.fromInt (k + 203)

        v204 =
            String.fromInt (k + 204)

        v205 =
            String.fromInt (k + 205)

        v206 =
            String.fromInt (k + 206)

        v207 =
            String.fromInt (k + 207)

        v208 =
            String.fromInt (k + 208)

        v209 =
            String.fromInt (k + 209)

        v210 =
            String.fromInt (k + 210)

        v211 =
            String.fromInt (k + 211)

        v212 =
            String.fromInt (k + 212)

        v213 =
            String.fromInt (k + 213)

        v214 =
            String.fromInt (k + 214)

        v215 =
            String.fromInt (k + 215)

        v216 =
            String.fromInt (k + 216)

        v217 =
            String.fromInt (k + 217)

        v218 =
            String.fromInt (k + 218)

        v219 =
            String.fromInt (k + 219)

        v220 =
            String.fromInt (k + 220)

        v221 =
            String.fromInt (k + 221)

        v222 =
            String.fromInt (k + 222)

        v223 =
            String.fromInt (k + 223)

        v224 =
            String.fromInt (k + 224)

        v225 =
            String.fromInt (k + 225)

        v226 =
            String.fromInt (k + 226)

        v227 =
            String.fromInt (k + 227)

        v228 =
            String.fromInt (k + 228)

        v229 =
            String.fromInt (k + 229)

        v230 =
            String.fromInt (k + 230)

        v231 =
            String.fromInt (k + 231)

        v232 =
            String.fromInt (k + 232)

        v233 =
            String.fromInt (k + 233)

        v234 =
            String.fromInt (k + 234)

        v235 =
            String.fromInt (k + 235)

        v236 =
            String.fromInt (k + 236)

        v237 =
            String.fromInt (k + 237)

        v238 =
            String.fromInt (k + 238)

        v239 =
            String.fromInt (k + 239)

        v240 =
            String.fromInt (k + 240)

        v241 =
            String.fromInt (k + 241)

        v242 =
            String.fromInt (k + 242)

        v243 =
            String.fromInt (k + 243)

        v244 =
            String.fromInt (k + 244)

        v245 =
            String.fromInt (k + 245)

        v246 =
            String.fromInt (k + 246)

        v247 =
            String.fromInt (k + 247)

        v248 =
            String.fromInt (k + 248)

        v249 =
            String.fromInt (k + 249)

        v250 =
            String.fromInt (k + 250)

        v251 =
            String.fromInt (k + 251)

        v252 =
            String.fromInt (k + 252)

        v253 =
            String.fromInt (k + 253)

        v254 =
            String.fromInt (k + 254)

        v255 =
            String.fromInt (k + 255)

        v256 =
            String.fromInt (k + 256)

        v257 =
            String.fromInt (k + 257)

        v258 =
            String.fromInt (k + 258)

        v259 =
            String.fromInt (k + 259)

        v260 =
            String.fromInt (k + 260)

        v261 =
            String.fromInt (k + 261)

        v262 =
            String.fromInt (k + 262)

        v263 =
            String.fromInt (k + 263)

        v264 =
            String.fromInt (k + 264)

        v265 =
            String.fromInt (k + 265)

        v266 =
            String.fromInt (k + 266)

        v267 =
            String.fromInt (k + 267)

        v268 =
            String.fromInt (k + 268)

        v269 =
            String.fromInt (k + 269)

        v270 =
            String.fromInt (k + 270)

        v271 =
            String.fromInt (k + 271)

        v272 =
            String.fromInt (k + 272)

        v273 =
            String.fromInt (k + 273)

        v274 =
            String.fromInt (k + 274)

        v275 =
            String.fromInt (k + 275)

        v276 =
            String.fromInt (k + 276)

        v277 =
            String.fromInt (k + 277)

        v278 =
            String.fromInt (k + 278)

        v279 =
            String.fromInt (k + 279)

        v280 =
            String.fromInt (k + 280)

        v281 =
            String.fromInt (k + 281)

        v282 =
            String.fromInt (k + 282)

        v283 =
            String.fromInt (k + 283)

        v284 =
            String.fromInt (k + 284)

        v285 =
            String.fromInt (k + 285)

        v286 =
            String.fromInt (k + 286)

        v287 =
            String.fromInt (k + 287)

        v288 =
            String.fromInt (k + 288)

        v289 =
            String.fromInt (k + 289)

        v290 =
            String.fromInt (k + 290)

        v291 =
            String.fromInt (k + 291)

        v292 =
            String.fromInt (k + 292)

        v293 =
            String.fromInt (k + 293)

        v294 =
            String.fromInt (k + 294)

        v295 =
            String.fromInt (k + 295)

        v296 =
            String.fromInt (k + 296)

        v297 =
            String.fromInt (k + 297)

        v298 =
            String.fromInt (k + 298)

        v299 =
            String.fromInt (k + 299)

        f j =
            String.fromInt j ++ v0 ++ v1 ++ v2 ++ v3 ++ v4 ++ v5 ++ v6 ++ v7 ++ v8 ++ v9 ++ v10 ++ v11 ++ v12 ++ v13 ++ v14 ++ v15 ++ v16 ++ v17 ++ v18 ++ v19 ++ v20 ++ v21 ++ v22 ++ v23 ++ v24 ++ v25 ++ v26 ++ v27 ++ v28 ++ v29 ++ v30 ++ v31 ++ v32 ++ v33 ++ v34 ++ v35 ++ v36 ++ v37 ++ v38 ++ v39 ++ v40 ++ v41 ++ v42 ++ v43 ++ v44 ++ v45 ++ v46 ++ v47 ++ v48 ++ v49 ++ v50 ++ v51 ++ v52 ++ v53 ++ v54 ++ v55 ++ v56 ++ v57 ++ v58 ++ v59 ++ v60 ++ v61 ++ v62 ++ v63 ++ v64 ++ v65 ++ v66 ++ v67 ++ v68 ++ v69 ++ v70 ++ v71 ++ v72 ++ v73 ++ v74 ++ v75 ++ v76 ++ v77 ++ v78 ++ v79 ++ v80 ++ v81 ++ v82 ++ v83 ++ v84 ++ v85 ++ v86 ++ v87 ++ v88 ++ v89 ++ v90 ++ v91 ++ v92 ++ v93 ++ v94 ++ v95 ++ v96 ++ v97 ++ v98 ++ v99 ++ v100 ++ v101 ++ v102 ++ v103 ++ v104 ++ v105 ++ v106 ++ v107 ++ v108 ++ v109 ++ v110 ++ v111 ++ v112 ++ v113 ++ v114 ++ v115 ++ v116 ++ v117 ++ v118 ++ v119 ++ v120 ++ v121 ++ v122 ++ v123 ++ v124 ++ v125 ++ v126 ++ v127 ++ v128 ++ v129 ++ v130 ++ v131 ++ v132 ++ v133 ++ v134 ++ v135 ++ v136 ++ v137 ++ v138 ++ v139 ++ v140 ++ v141 ++ v142 ++ v143 ++ v144 ++ v145 ++ v146 ++ v147 ++ v148 ++ v149 ++ v150 ++ v151 ++ v152 ++ v153 ++ v154 ++ v155 ++ v156 ++ v157 ++ v158 ++ v159 ++ v160 ++ v161 ++ v162 ++ v163 ++ v164 ++ v165 ++ v166 ++ v167 ++ v168 ++ v169 ++ v170 ++ v171 ++ v172 ++ v173 ++ v174 ++ v175 ++ v176 ++ v177 ++ v178 ++ v179 ++ v180 ++ v181 ++ v182 ++ v183 ++ v184 ++ v185 ++ v186 ++ v187 ++ v188 ++ v189 ++ v190 ++ v191 ++ v192 ++ v193 ++ v194 ++ v195 ++ v196 ++ v197 ++ v198 ++ v199 ++ v200 ++ v201 ++ v202 ++ v203 ++ v204 ++ v205 ++ v206 ++ v207 ++ v208 ++ v209 ++ v210 ++ v211 ++ v212 ++ v213 ++ v214 ++ v215 ++ v216 ++ v217 ++ v218 ++ v219 ++ v220 ++ v221 ++ v222 ++ v223 ++ v224 ++ v225 ++ v226 ++ v227 ++ v228 ++ v229 ++ v230 ++ v231 ++ v232 ++ v233 ++ v234 ++ v235 ++ v236 ++ v237 ++ v238 ++ v239 ++ v240 ++ v241 ++ v242 ++ v243 ++ v244 ++ v245 ++ v246 ++ v247 ++ v248 ++ v249 ++ v250 ++ v251 ++ v252 ++ v253 ++ v254 ++ v255 ++ v256 ++ v257 ++ v258 ++ v259 ++ v260 ++ v261 ++ v262 ++ v263 ++ v264 ++ v265 ++ v266 ++ v267 ++ v268 ++ v269 ++ v270 ++ v271 ++ v272 ++ v273 ++ v274 ++ v275 ++ v276 ++ v277 ++ v278 ++ v279 ++ v280 ++ v281 ++ v282 ++ v283 ++ v284 ++ v285 ++ v286 ++ v287 ++ v288 ++ v289 ++ v290 ++ v291 ++ v292 ++ v293 ++ v294 ++ v295 ++ v296 ++ v297 ++ v298 ++ v299
    in
    f


main : Program () () ()
main =
    let
        ws =
            List.map wide (List.range 1 4)

        keep =
            wide 7

        _ =
            log (String.join ";" (List.map small (List.reverse (List.map up ws))))

        _ =
            log (String.join ";" (List.map small (List.sortBy (\w -> 0 - w.n) (List.reverse ws ++ [ keep ]))))

        _ =
            log (small (times 5 up (wide 3)) ++ small (times 5 up keep) ++ small keep)

        _ =
            log (Debug.toString ( wide 3 == wide 3, up (wide 3) == wide 3, List.member (up keep) [ keep, up keep ] ))

        _ =
            log (showC (times 3 turn (con 1)) ++ showC (con 2) ++ Debug.toString ( con 1 == con 1, con 1 == con 2, con 1 == D 1 ))

        _ =
            log (String.join ";" (List.map (\k -> showE (times k step G)) (List.range 0 14)))

        c =
            closure 5

        _ =
            log (String.join ";" (List.map c [ 1, 2, 3 ]) ++ closure 6 1)

        _ =
            log (String.join ";" (List.map2 (\f x -> f x) [ c, c, closure 1 ] [ 4, 5, 6 ]))

        _ =
            log (String.concat (List.map (\( a, w ) -> small w ++ a) (List.map2 Tuple.pair [ "p", "q" ] ws)) ++ Maybe.withDefault "-" (Maybe.map small (List.head (List.drop 2 ws))))
    in
    Platform.worker { init = \_ -> ( (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
