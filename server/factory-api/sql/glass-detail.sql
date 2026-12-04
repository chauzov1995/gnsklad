SELECT
        M.Art_Material,
        TP.MName AS NAMEF,
        sum(m.kolvo) as KOLVO_S
      FROM
        MKonstr M
      LEFT JOIN
        TPrice TP ON TP.Articul = M.Art_Material
      WHERE
        M.CustomID = ? AND M.Art_Material = ?
      GROUP BY
        TP.MName, M.Art_Material
