-- the bouncing ball program (non-interactive)...

module Main exposing (main)

import GraphicSVG exposing
  ( Collage, Stencil, Shape, collage, circle, square, text
  , centered, bold, filled, move, outlined, solid
  , Color, red, green, blue, black )
import GraphicSVG.App exposing
  ( GameApp, GetKeyState, Keys(..), KeyState(..), gameApp )

type Msg
  = Tick Float GetKeyState

type alias Model =
  { x : Float, y : Float, vx : Float, vy : Float, color : BallColor }

type BallColor = Red | Green | Blue

collageSize : Float
collageSize = 500

ballSize : Float
ballSize = collageSize / 25

boundary : Float
boundary = collageSize / 2 - ballSize

init : Model
init = { x = 0, y = 0, vx = 2, vy = 3, color = Red }

update : Msg -> Model -> Model
update msg model =
  case msg of
    Tick _ ( keys, _, _ ) ->
      let ncol = case keys (Key "c") of
            JustDown ->
              case model.color of
                Red -> Green
                Green -> Blue
                Blue -> Red
            _ -> model.color
          nx = model.x + model.vx
          ny = model.y + model.vy
          (nnx, nvx) =
            if nx <= boundary && nx >= -boundary then (nx, model.vx)
            else if nx > 0 then ( boundary - nx + boundary, -model.vx )
                 else ( -boundary - nx - boundary, -model.vx )
          (nny, nvy) =
            if ny <= boundary && ny >= -boundary then (ny, model.vy)
            else if ny > 0 then ( boundary - ny + boundary, -model.vy )
                 else ( -boundary - ny - boundary, -model.vy )
      in { x = nnx, y = nny, vx = nvx, vy = nvy, color = ncol }

ball : Stencil
ball = circle ballSize

border : Shape Msg
border = square collageSize |> outlined (solid 2) black

helpString : Shape Msg
helpString = text "Select this window and press the \"c\" key to rotate ball colors..."
               |> bold |> centered
               |> filled black |> move ( 0, collageSize / 2 - 10 )

view : Model -> Collage Msg
view model =
  let col = case model.color of
        Red -> red
        Green -> green
        Blue -> blue
  in
  collage collageSize collageSize
    [ ball |> filled col
           |> move (model.x, model.y)
    , border
    , helpString
    ]

main : GameApp Model Msg
main =
  gameApp Tick
    { model = init
    , title = "Bouncing Ball" -- NOT DOCUMENTED!!!!
    , update = update
    , view = view
    }