module Main exposing (main)

import Html


type Column a
    = Column { name : String, sortable : Maybe (a -> a -> Order), get : a -> String }


string : (a -> String) -> String -> Column a
string get name =
    Column { name = name, sortable = Just (\a b -> compare (get a) (get b)), get = get }


header : Column a -> String
header (Column col) =
    if col.sortable /= Nothing then
        col.name ++ "*"

    else
        col.name


cells : List (Column a) -> List a -> List String
cells cols rows =
    List.concatMap (\r -> List.map (\(Column c) -> c.get r) cols) rows


columns =
    [ string .id "ID" ]


show xs =
    Html.text (String.join "," xs)


same : { r | id : String } -> { r | id : String } -> Bool
same a b =
    a == b && a.id == b.id


main =
    show
        (List.map header columns
            ++ cells columns [ { id = "a", n = 1 }, { id = "b", n = 2 } ]
            ++ cells columns [ { id = "c" } ]
            ++ [ if same { id = "a", n = 1 } { id = "a", n = 2 } then
                    "same"

                 else
                    "differs"
               , if same { id = "a" } { id = "a" } then
                    "same"

                 else
                    "differs"
               ]
        )
