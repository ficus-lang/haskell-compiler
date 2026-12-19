module Clock exposing (ago, dateTime, hhmm, hhmmss)

{-| PG-2b: local times for the page, from milliseconds since 1970 and the browser's offset from UTC in minutes (east
positive: the glue passes -Date.getTimezoneOffset()). No elm/time zone tables: the page only shows its own times.
-}


type alias Parts =
    { year : Int, month : Int, day : Int, hour : Int, minute : Int, second : Int }


parts : Int -> Int -> Parts
parts tz ms =
    let
        secs =
            floorDiv ms 1000 + tz * 60

        days =
            floorDiv secs 86400

        rest =
            secs - days * 86400

        -- days since 1970-01-01 to a civil date (H. Hinnant's algorithm)
        z =
            days + 719468

        era =
            floorDiv z 146097

        doe =
            z - era * 146097

        yoe =
            (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365

        doy =
            doe - (365 * yoe + yoe // 4 - yoe // 100)

        mp =
            (5 * doy + 2) // 153

        d =
            doy - (153 * mp + 2) // 5 + 1

        mo =
            if mp < 10 then
                mp + 3

            else
                mp - 9

        y =
            yoe
                + era
                * 400
                + (if mo <= 2 then
                    1

                   else
                    0
                  )
    in
    { year = y, month = mo, day = d, hour = rest // 3600, minute = modBy 60 (rest // 60), second = modBy 60 rest }


floorDiv : Int -> Int -> Int
floorDiv a b =
    floor (toFloat a / toFloat b)


two : Int -> String
two n =
    String.padLeft 2 '0' (String.fromInt n)


hhmm : Int -> Int -> String
hhmm tz ms =
    let
        p =
            parts tz ms
    in
    two p.hour ++ ":" ++ two p.minute


hhmmss : Int -> Int -> String
hhmmss tz ms =
    let
        p =
            parts tz ms
    in
    two p.hour ++ ":" ++ two p.minute ++ ":" ++ two p.second


{-| "14:03:22" today, else "18 Dec 14:03".
-}
dateTime : Int -> Int -> Int -> String
dateTime tz now ms =
    let
        p =
            parts tz ms

        n =
            parts tz now
    in
    if p.year == n.year && p.month == n.month && p.day == n.day then
        hhmmss tz ms

    else
        String.fromInt p.day ++ " " ++ monthName p.month ++ " " ++ hhmm tz ms


monthName : Int -> String
monthName m =
    case m of
        1 ->
            "Jan"

        2 ->
            "Feb"

        3 ->
            "Mar"

        4 ->
            "Apr"

        5 ->
            "May"

        6 ->
            "Jun"

        7 ->
            "Jul"

        8 ->
            "Aug"

        9 ->
            "Sep"

        10 ->
            "Oct"

        11 ->
            "Nov"

        _ ->
            "Dec"


{-| "just now", "5 s ago", "3 min ago", "2 h ago", "4 d ago".
-}
ago : Int -> Int -> String
ago now ms =
    let
        s =
            max 0 (floorDiv (now - ms) 1000)
    in
    if s < 5 then
        "just now"

    else if s < 60 then
        String.fromInt s ++ " s ago"

    else if s < 3600 then
        String.fromInt (s // 60) ++ " min ago"

    else if s < 86400 then
        String.fromInt (s // 3600) ++ " h ago"

    else
        String.fromInt (s // 86400) ++ " d ago"
