module DomSvg exposing (main)

import Html
import Html.Attributes
import Svg exposing (..)
import Svg.Attributes exposing (..)


main : Html.Html msg
main =
    Html.div []
        [ svg [ viewBox "0 0 100 100", width "100", height "100", class "pic" ]
            [ defs [] [ linearGradient [ id "g1", gradientUnits "userSpaceOnUse" ] [ stop [ offset "0", stopColor "red" ] [] ] ]
            , circle [ cx "50", cy "50", r "40", fill "red", stroke "black", strokeWidth "2" ] []
            , rect [ x "10", y "10", width "20", height "20", rx "3" ] []
            , Svg.path [ d "M10 10 L 90 90", fillOpacity "0.5" ] []
            , g [ transform "translate(1,2)" ] [ text_ [ x "1", y "2", textAnchor "middle" ] [ text "label & <svg>" ] ]
            , use [ xlinkHref "#g1", xmlSpace "preserve" ] []
            , Svg.title [] [ text "a title" ]
            , Svg.style [] [ text "circle > rect { fill: red }" ]
            , foreignObject [ width "10", height "10" ] [ Html.div [ Html.Attributes.class "inside" ] [ Html.text "html in svg" ] ]
            , Svg.node "br" [] []
            , Svg.node "feGaussianBlur" [ stdDeviation "2" ] []
            ]
        ]
